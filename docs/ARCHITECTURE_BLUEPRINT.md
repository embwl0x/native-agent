# NativeAgent Architecture Blueprint

Find the type that owns a behavior and follow the call from a surface through
the resident runtime to its result, record and presentation.

## Runtime Shape

`NativeAgentAppMain` installs the Mac ports and starts `NativeAgentApp`.
`NativeAgentEngine` composes the resident engine and supplies its chat
clients. `BodyFaceProcess` starts `NativeAgentFaceApp`, which draws the Mac
window. The window outlives its body and stands until the next body's window
takes over ([Face Link](../Modules/NativeAgentCore/FACE_LINK.md#when-the-body-goes)).

`script/sync_build_declarations.rb` copies app package dependencies and
resources from `project.yml` into the root SwiftPM manifest, and the external
package requirements back from it. Embedded targets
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
| `Modules/NativeAgentShared/Sources/NativeAgentShared/` | Shared Mac/iPhone declarations |
| `iOS/NativeAgentMobile/Sources/` | iPhone UI and sync adapters |
| `Modules/NativeAgentCore/Sources/NativeAgentCore/ProcessIO/ProcessPipeDrain.swift` | Nonblocking pipe reads and EOF settlement |
<!-- END GENERATED BLUEPRINT -->

## High-Level Flow

| Behavior | Follow the owners |
|---|---|
| A message arrives | `MacChatTurnRuntime` on Mac, `ICloudIncomingTurnForwarder` for the phone, `TelegramPollLoop`, `SlackSocketModeLoop` and `ClaudeBridgeMessageRuntime` connect their surfaces to the resident chat path. `TurnAdmission` holds admission and arrivals. `TurnRunner` carries the admitted `Turn` through request assembly, tool rounds and settlement. See [Anatomy of a Turn](ANATOMY_OF_A_TURN.md) for state keyed by `NativeAgentCore.TurnPart` and [Stop](STOP.md) for settlement. |
| The agent acts | `ToolDispatcher` exposes `app` to the model. `AppToolExecutor` routes Home, page and item reads and uses `AppActions` for discovery and action binding. `AppActionEnvironment` carries admission to execution through the Trust and domain owners. See [One Door](ONE_DOOR.md) for discovery, authority, cards and receipts. |
| A part runs | `AbilityStore` owns part files and run state. `Parts` owns authored publication and execution, `AppScriptRunner` binds ad hoc scripts to the door, and BodyRuntime's `TurnProgram` runs the selected turn program. They reach `OwnedProgramRunner` for JavaScript execution. See [the part contract](skill_manifest_spec.md#the-one-form). |
| Something happens | Sources post a `Happening` through `Attention`. The intake commits it in `ExperienceStore` before handing it to `NativeCognitionRuntime`. The selected turn program supplies `weigh` for attention. `OrganismKernel` folds the body's share of lived moments. See [Experience](EXPERIENCE.md), [Attention](SUBCONSCIOUS.md#attention) and [Organism](ORGANISM.md). |
| Time or a watched source is due | `OneClock` holds declared deliveries for each data root, including Calendar's next window entry. `NativeAgentEngine.registerClockOwners` connects scheduled work, `ConnectorReadiness` coalesces EventKit changes for the Calendar and Reminders watches, `GrantedSenses` reads each granted source when it changes, and `PartWakeCoordinator` routes matching signals to parts. See [Intentions](INTENTIONS.md#what-stays-a-rhythm). |
| The user reads or answers | `FaceFeedSource` carries typed slots and `FaceActRouter` returns commands to body owners. `BodyFaceConnection` serves the Mac Face. `MacSyncEngine` publishes phone snapshots that `iCloudSyncEngine` reads. `ForPerson` holds experience-backed matters and `AttentionRouter` owns delivery. See [Face Link](../Modules/NativeAgentCore/FACE_LINK.md), [Mobile companion](mobile_companion.md#transport-architecture) and [Experience](EXPERIENCE.md#delivery-and-face). |

`BotRunnerScheduler` admits helper jobs to `BotRunner`. The engine supplies the
helper's chat driver through `NativeAgentEngine.standingBotSession`. Each helper
uses its own transcript. See [Session conversations](session-conversations.md).

### Sense Helper Boundary

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentSenseHost/*.swift Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseHostLocator.swift Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseSandboxProfile.swift -->
| File | Responsibility |
|---|---|
| `Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseHostLocator.swift` | Installed helper address |
| `Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseSandboxProfile.swift` | Deny-default helper reach and exact-IP network fences; a reader takes no file from the private stores, the workspace and what stands in Make excepted |
| `JavaScriptProgramRuntime+Bindings.swift` | Host namespace resolution and native call dispatch |
| `JavaScriptProgramRuntime+Bytes.swift` | JavaScript text, typed bytes and compression operations |
| `JavaScriptProgramRuntime.swift` | JavaScriptCore context lifetime, source leases, bounded execution and the view of what a script returned, its calls closed first and only its own fields taken into the ending written here: the whole text behind a piece cut in the middle of a sentence, the value behind a field read in the wrong place |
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

The rows live in the source files. The tables below stay empty in this
repository and are filled once in the public export (`--fill`). To ask what
owns something, print the matching rows:
`swift script/generate_architecture_blueprint.swift MyQueue waiting`.
A new folder needs its own table here, so its rows have a place.
See [Executable Architecture Policy](#executable-architecture-policy) for
what its check covers. Read the named declaration for the behavior.

## App Source Map

### App

Directory: `Sources/NativeAgentApp/`

At launch the coordinator and Face share the body's `AppModel.loadChatState`. The body
reads session identities, pins and the anchor, then `BodyChatCommands` commits
the selection. From then on the window owns where the user is. The remembered conversation gets no speculative transcript
read. Publishing the selection schedules the ordinary session list read
with retention and sidebar titles, turn lifecycle repair and stale-state
pruning against the still-current index at utility priority. This work
runs independently of whether [Face](../Modules/NativeAgentCore/FACE_LINK.md)
shows the returned identity.

`BodyFaceTranscripts` says what was said in a conversation, and the window that shows
it holds it and presses it. The window asks (`readConversation`) with the stretches it holds,
how much more it wants at either end of one, a message or a row's number it wants to stand at, and
the last answer it applied. On opening, reconnecting or changing reach it sends the digests of its rows. The body opens the rows of those stretches (`TranscriptsFacade.stretches`), never cutting
a run of steps, and answers with each stretch's order and how many rows are missing before it, only the rows whose digest
differs and the revision the answer stands at. For the same reach the watch answers from its latest reading
with replacements, removed and inserted ranges and changes to the gaps and lines above. A mismatched
answer gets the full order again. A place asked for
that is not among the rows answered comes back as `missing`, whatever the reason. A contact's
thread (`contact:<id>`) is answered the same way.

From above, the window asks for the sittings of a shown conversation (`readSittings`) and holds none of their rows
for it: each `TalkSitting` is the message it opens at, that message's place in the whole, when it began, its first words
and a few of the pictures made in it. They are read from what is held of each row (`TranscriptsFacade.sittings`),
and only the rows with those pictures are opened.

`HeldRowMaker` is the one maker of a `HeldRow`. The row's face says everything drawn
beside it: Waiting, Stopped partway, Desk titles, the undo still held, the words left
open, whose words it answers, its cards, its trouble, a contact message's standing and
the part that can't be read. Its things are its files, views, cards, approvals and a
routed message's words. A step's input, result, before and after stay in the body. Rows
are made off the main actor and remembered, with their digest, while the message, what
it stands among and its files are unchanged. The digest is the same from any body: a
file's grant is named by the file's own identity (`AttachmentFiles`), so only a changed
file changes it.

For each conversation shown the body posts one notice, `ConversationFace`: a revision
that moves when an answer would differ, the row being written whole with its newest
words, what was last said and what waits on the user. The newest value replaces one not
yet sent. A revision counts within the life of one body, so a new body's never passes
for an old one's. A conversation nobody shows is not watched or made, and its rows and
reach are let go.

A page takes the end of the conversation's file (`StandingTranscripts.end`), as far back as it shows, and
an extension keeps the rows it has and reads the ones before them. A partial reading can only serve a
display extent it covers. Turn preparation, export and explicit full
refresh still read complete history independently of what is shown.
`isComplete` records whether the projection includes the beginning.

`TranscriptsFacade` keeps the reach of a shown conversation's newest stretch
(64 rows at first), so a later read of its file reaches as far; the stretches away
from it are read as they are asked for. The rows open now stand by their own marks in
one 32 MiB store for every conversation (`DecodedRows`): the ones used longest ago
leave first, and are read from their file when asked for again.
`TranscriptsFacade` accepts a missing message file only for a session indexed
with zero messages.

`TranscriptDocumentController` asks for 64 rows more within a viewport of either
end of what it holds, or when the page leaves space on screen, once what it holds is
drawn (a whole page's step carries `pageRows`). Select All asks for the whole and
waits until AppKit has the entire document. A message reveal and a place in the talk
ask for 64 rows either side. Copy, Copy as Markdown, Remember and
Revise wait only for the opening rows when the viewport cut a message.
A reveal lands on the paragraph containing the search words, or the first
paragraph of the message, and shows the text view's find indicator. Only the
body's word that the message is gone, or a page printed whole that holds its row and doesn't
show it, settles the reveal as missing. A reveal for another conversation never lands here.

Each window's `TranscriptDocumentHandle` remembers the top visible block,
its message and line offset in memory when the reader leaves a conversation
away from its end. Leaving at the end clears the saved place. The body
answers with the 64 rows either side of a saved message. One that is not among them
or being written comes back as `missing`, so the window can clear that exact
pending and saved place.
The window aligns the saved block to the top when it arrives, without a find
indicator or opening a fold. A reader move or explicit reveal cancels a
pending restoration. When older paragraphs arrive above the viewport, the
reader keeps the visible line at its offset through layout and yields to
the user's next scroll.
When a conversation can't be read, the cause stands over the rows held, with Try again,
until a question is next answered.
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
`BodyFaceTranscripts` reads both from the conversation and the row's face carries
them; nothing else is claimed.
`BodyFaceTranscripts` sets `waitingForPerson` to `true` for a visible pending
approval or inline card needing attention. With neither visible, a partial
read yields `nil` and a complete read yields `false`. See
[Face Link](../Modules/NativeAgentCore/FACE_LINK.md) for the lifecycle.

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/FaceConnection/ -->
| File | Owns |
|---|---|
| `AttachmentFiles.swift` | A saved attachment's file grant and, for a picture, its upright size in pixels, read once per version of the file, the grant named by the file's own identity so every body names it alike; a file no longer on disk says so by its own code |
| `BannerReplies.swift` | `BannerReplies`: the one owner of what the user typed into a notification, kept in this app's own preferences before anything else happens and handed to the window one at a time until each one lands; only an unaddressed notice starts a conversation, and only once the window stands; a named answer goes by its conversation and message, and a missing conversation leaves the words unsent; handed again each time the window connects, never twice for a message its conversation already holds; one the conversation refused is kept with the reason and stands there unsent, also in a window opened later, until it goes or the user lets it go; a notification about one says why it waits, never the words |
| `BodyCardActions.swift` | Body-owned inline interaction answers and verified-control settlement |
| `BodyFaceConnection.swift` | Body pipe endpoint: the window's attach, held until the body it joins stands, with everything it asked meanwhile in line behind it; feed receipts, act dispatch and correlated window calls; whether the body leaves for good or is replaced is its last word, written whether or not the window had joined, and its answer is not waited for; who closed the link first (`windowLeft`) |
| `BodyFaceDoctor.swift` | Doctor reads the only Inspector and binds subscription repair to its connection and view |
| `BodyFaceMotor.swift` | Connection-held motor acknowledgments and driving feedback for the separate face; pointer notes cross at most one per 16 ms |
| `BodyFaceNotifications.swift` | Native notification effects retain their originating renderer and canonical body action owner; `destination(in:)`, the one place a notification points at: a request where it stands in a conversation, else among the approvals, the conversation and the very message it announced, a Desk item, a page or a card's transcript row; a reply is `BannerReplies`' |
| `BodyFacePalette.swift` | What an open palette holds, read once when it opens and again when an owner changes, and the passages its query finds inside memories and, from three characters or an unspaced word, conversations, found again with it |
| `BodyFacePresentation.swift` | Connection-bound tool presentations and applied-frame page screenshots |
| `BodyFaceProcess.swift` | Body-owned child process, started before the body stands and joined to it when it does (`join`), inherited pipes and explicit window reopening; a summon press is one call at a time, handing over activation only for an opened chat; what the user hands over and a reply typed into a notification start the process, when it is not up, without its window; process exit owns retirement; the windows of an earlier body stand (`standing`) until the new one relieves them, and one whose link this body gave up is left standing the same way; as this body goes it says whether it quits or is replaced and waits for no window |
| `BodyFaceServices.swift` | Body-owned Make saves with picture omissions, contact, Desk, graph and resource acts for the separate window; opening or closing a Desk item answers once the window holds the page that shows it (`showDesk`); `table.words` reads what one card of the saved table says, `piece.told` what the user said of one version of a piece and the files it was made by |
| `BodyFaceTranscripts+Answer.swift` | The watch answers from its latest reading against the order and digests the window acknowledged. Opening, reaching and mismatched answers take a fresh reading and return the full order |
| `BodyFaceTranscripts+Find.swift` | Words looked for in a shown conversation: its finder is read from the whole of it, made into the same rows a window holds, without publishing or paging any of it to the window, again only when what it was read from changed, and dropped when no reader looks for words or nobody shows the conversation; the reply being written is searched in its words as they stand |
| `BodyFaceTranscripts+Notice.swift` | The one notice of a shown conversation: its revision, which moves when an answer about it would differ, the row being written with its newest words as it leaves, and what it says and waits on; made while it is watched for what its rows stand among, and the newest value replaces one not yet sent |
| `BodyFaceTranscripts+Reading.swift` | One reading of a conversation or a contact's thread: its messages with what each stands among (what is out, what a return answers, the undo still held, its cards' Inbox rows, its views' drawings, what a session its newest answer stood on came to since), whether it waits on the user and the newest thing the agent said in it |
| `BodyFaceTranscripts+Sittings.swift` | A shown conversation's sittings, each with a few of the pictures made in it, in one answer and without any of its rows |
| `BodyFaceTranscripts.swift` | What the window asks of a conversation: the acts on one, who shows it, the replies on their screens and the exact reply entered directly, with one watch and one memory of its rows for each conversation shown, let go when nobody shows it; and the Markdown export |
| `BodyFaceVoice.swift` | Body microphone, readings (`ReadAloud`), unsent speech and attachment intake for the window |
| `BodyFaceWorks.swift` | What became of one piece of work the window asked for by its operation id (a Make export, an image made again): still under way, its own result or its own failure, for the window's Check and for the same id asked again, which runs nothing (an export waiting for its place goes on); this process's record only, so work from before a restart is said to be unknown |
| `BodyFollowHistory.swift` | Attach the connected Face to presentation memory and submit journal receipts |
| `BodyInboxCardActions.swift` | Copied Inbox effects return through its pipe; draft receipts confirm the applied renderer edit |
| `BodyOAuthPlatform.swift` | Body OAuth protocol adapter; only authentication-session presentation crosses the pipe |
| `BodyQuietChatCommands.swift` | Connection-held quiet composer snapshots, CAS edits and canonical session commands; the invoking turn checked for every view, the Work pane's own state only for what opens in it |
| `BodySettingsActHandler+Day.swift` | The user's first return after a night offers Today once, in the HUD on the card and in the window as a page, never over a draft or a turn of theirs |
| `BodySettingsActHandler.swift` | Body platform acts, chat settings and grant refreshes, mounted presentation demands and pipe-owned reverse calls |
| `BodySettingsPreferences.swift` | Body dispatcher preference projection and declaration reads; a publish names the keys that changed to the Settings page |
| `CommandPaletteInventory.swift` | Everything the palette can jump to, in the order equal matches keep: pages, place names, tabs, own pages, settings, Desk items, dreams, helper replies, memories, actions, conversations |
| `FaceBody.swift` | `FaceBody`: what a window is joined to once the body stands: its feed, its acts, and what the body does as the window connects and goes |
| `HeldRowMaker+Things.swift` | What a row's attachments are resolved to, once for the window that draws them and the find that reads them: each file's grant and a picture's size, each shown view's drawing, each card's and approval's Inbox row and a routed message's words; a step's things on their own, when the window asks or a find reads their names; and the pictures in a sitting's rows |
| `HeldRowMaker.swift` | `HeldRowMaker`: the one maker of a `HeldRow` from a saved message and what it stands among, without what a window never draws; each row of a shown conversation is remembered with its digest while its message, what stands beside it, the Desk titles and the undo it names and its files are unchanged |
| `NativeAgentEngine+CardPlace.swift` | `cardPlace`: the conversation and the very row where a request or a card stands, nil where it has none of its own and reads in the Inbox; a press on a card and a press on its notification land by it |
| `QuietSelfAdminRender.swift` | Read Chat text from one independent transcript and render page-owner text, card facts, catalog and screenshots |
| `RowBeside.swift` | `RowBeside`: what a row stands among that is drawn with it (its step with only the titles and sends it looked up, its quiet word, the open words it said, whose words it answers, its Inbox rows and drawings, its trouble, the lines under it), and `ConversationStanding`: everything an answer about a conversation comes from, so two that are equal give the same answer |
| `SettingsNavigation.swift` | Body navigation requests opening the renderer's canonical Settings pages |
| `TranscriptFinder.swift` | `TranscriptFinder`: one whole conversation as the words its transcript shows, built from the same rows and blocks the window prints, published whole by the newest read only (`LatestRead`) and read again only where it changed; the places the asked words stand in its finished part, kept while the words are, typing more searching only what the wider words found, and in the reply being written, built from its row each time |
| `TranscriptFinding.swift` | `TranscriptFinding`: what the find in one conversation holds while words are being looked for: its finder, what its document was read from (`Sight`: the conversation as it stands, its live views' drawings and places and the Inbox's revision) and the read under way, shared by every reader looking in it and ended with the last one's words or when nobody shows the conversation |
<!-- END GENERATED BLUEPRINT -->

### Face

Directory: `Sources/NativeAgentFace/Chat/`

`NativeAgentFaceApp` mounts the window from `FaceSession`.
`HeldConversation` is a conversation as the window holds it: the stretches of
its rows that are here and how many are missing between them, the lines above, the notice, the user's place. The last twelve conversations stay in memory and
the newest 24 on disk (`window_picture/`), written when a row settles or the
conversation is left, never for the row being written. `HeldPicture.press` is the
window's one press over them; the main window, detached panels, the HUD, Shotgun,
contact threads and page capture are readers of it (`HeldPrint`).
`TranscriptDocumentController` asks for each next step after the version it shows and lays it. See [Face Link](../Modules/NativeAgentCore/FACE_LINK.md).

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Chat/ -->
| File | Owns |
|---|---|
| `Aloud.swift` | What VoiceOver is told once, queued behind the current reading, from the place each settles: an answer or a message of the agent's when the body has filed it whole (`SessionNavigationFace.Arrival`), with its conversation's name when that one is not in view; what comes to wait on the user, as the waiting list takes it in; a notice as it is pushed. Chat goes to each announced answer in order. A direct entry waits for the body to confirm it, across arrivals and reconnection. Nothing older than this window is said, so one that takes over repeats nothing |
| `ChatFaceCalls.swift` | Mounted conversation, detached-window, composer and acknowledged chat-draft reverse calls, what the user hands over from outside, what waits on them and a reply typed into a notification |
| `ChatFocusedCommands.swift` | The Chat menu and its keys act on the chat in the window that has the keyboard, the full window, the HUD or a detached chat alike: each shown chat holds its acts for its window, and the menu follows its conversation, whether it can stop and the next answer announced to VoiceOver |
| `ChatShellPresentation.swift` | `ChatShellStatus`, `ChatShellCopy`; the conversation's own read and failure status and composer/greeting copy |
| `ChatShellViews.swift` | Shared header with its sign of what waits on the user and the room column it sits in, conversation slot rows (a running one says so in place of its age, beside its origin; one whose pin could not be read marks it at rest), title selections, row-local relative age, the empty room's greeting and its chips, the conversation's waiting line, `chatNotice`, and the surface a transcript notice sits on (HUD glass inside the HUD) |
| `ChatTranscriptRoom.swift` | The room of the conversation the user is in: the last few stay drawn behind the open conversation while memory is available so coming back shows their words and place at once, an empty one can be typed into before the body has it, and a refusal is said here with Try again and one step back |
| `ChatView+Attachments.swift` | `ChatView`: `toggleVoice`, `captureScreen` |
| `ChatView+Conversation.swift` | Conversation column, its header and composer dock |
| `ChatView+DetachedSessionMenu.swift` | `DetachedSessionMenu`: conversation window commands |
| `ChatView+PinnedSessions.swift` | `ChatView`: a conversation dropped on the chat is pinned and opened |
| `ChatView+SessionActions.swift` | Conversation export; saved transcript and speech remain body-owned |
| `ChatView+ShellColumn.swift` | `ChatView`: conversation sections that hold their rows and folds, narrowed in the window as the search is typed, by words made ready off main when a row changes, with the body’s matches folded in, archive and row commands |
| `ChatView+SlashCommands.swift` | The main chat's send, and what each slash command does |
| `ChatView.swift` | `ChatView`: local composer state, feed demands and mounted lifecycle; stale-panel notice leaves |
| `ChatViewStateCoordinators.swift` | Composer clearance, one-shot clear, occurrence-preserving toasts that end with the conversation they belong to and are said to VoiceOver as each comes up where nothing else says them (`aloud`), and Shotgun's turn-steps face |
| `DetachedChatPanel.swift` | `DetachedChatWindowController`: session windows, pins, frames and focus; those that come back with the window draw what it holds, before the body is there, and leave the keyboard where the user has it |
| `DetachedChatPanelView.swift` | `DetachedChatPanelView`: the session's composer, its window's transcript handle, its Latest and, outside the HUD, whose card says it, the sign of what waits; another conversation is taken up in place, the view and its composer kept |
| `MacChatOtherSessionsBanner.swift` | Shared cross-conversation movement with existing navigation; its Stop names the turn it shows |
| `SentMessageFoot.swift` | `SentMessageFoot`: what stands under the user's own message that did not go, in the transcript and in a helper's thread: why, Send again, Edit and Remove |
| `SessionDragSourceView.swift` | `SessionDragSource`: AppKit desktop-detach bridge; one shared mouse monitor, installed while a row exists, routes a press to the row under the pointer |
| `SessionRow.swift` | One finish for a conversation rename on submission, focus loss, Escape or disappearance |
| `TurnFace+View.swift` | Session-keyed turn slot reads, the chosen conversation's turn shown for as long as it is chosen (`showTurn`), and rendering of encoded preview images |
<!-- END GENERATED BLUEPRINT -->

#### Accounts

Directory: `Sources/NativeAgentFace/Accounts/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Accounts/ -->
| File | Owns |
|---|---|
| `AccountSignInList.swift` | `AccountSignInList`: the accounts that connect in one press, a sign-in already on this Mac first, then every browser sign-in |
| `AnthropicSetupTokenInput.swift` | A protected shared form sends transient setup-token bytes to the Anthropic owner; its Save and close are drawn by the setup sheet through a `FaceProtectedFormHandle`, and a save hands back to the sheet to read the account again |
| `AppConnectorPlatform.swift` | Protected account windows requested by the body, each showing its name, that it is being protected and Cancel from its first frame; an account's window is titled with its name and hugs its sheet |
| `CodexCLIOfferView.swift` | `CodexCLIOfferView`: the Codex CLI sign-in found on this Mac, offered as another way into ChatGPT (use it or ignore it), and the repair of its unreadable saved consent |
| `ConnectorWizardView.swift` | Protected shared Slack setup retains public edits and sends token bytes only to its native owner |
| `GrokSecureSetupCard.swift` | Shared protected routine entry sends transient credentials to the native Grok owner |
| `NativeOAuthPlatform+SessionRunner.swift` | Authentication callbacks, explicit cancellation and one session settlement |
| `NativeOAuthPlatform.swift` | Authentication-session presentation scoped to the body's operation |
| `OAuthSignInButton.swift` | `OAuthSignInButton`: the inline browser sign-in (setup, empty chat and the waiting turn) on an `OAuthSignInFlow`, its words in `OAuthSignInPresentation`, and the `OAuthProvider` accounts that sign in that way |
| `OAuthSignInFlow.swift` | `OAuthSignInFlow`: one provider's browser sign-in run with the result spoken once for VoiceOver and its credential acts (sign out, Codex CLI consent), held by AppModel across setup, chat and Providers |
| `ProtectedFaceEntry.swift` | Credential-sheet content appears only after its actual window is excluded by the body; until then `ProtectingRoom` says whose window it is, that it is being protected, and Cancel, and holds no input |
| `ProviderConfigSheet.swift` | One setup sheet for every account, filled by its `ProviderSetupWords`: one sentence, the one field or Sign in button, the Chat model choice, other ways in and the account's care folded away, and one primary action at the bottom trailing edge that becomes Done once connected; the sheet hugs what it shows and scrolls above its buttons when space runs out; protected drafts and committed account readbacks |
| `ProviderPrimaryButtonStyle.swift` | `ProviderPrimaryButtonStyle`: the setup sheet's primary on the one main button (`NativeAgentMainButton`) fill, which, while it cannot act yet, keeps its fill at half strength so it still reads as the button that will act |
| `ProviderSetupWords.swift` | `ProviderSetupWords`: the only thing a provider supplies to its setup sheet — how it connects (browser sign-in, an API key, a token a command prints, or a sign-in its own file holds), the one short sentence saying where that comes from and a quiet second line, the field's words, any other way in, and which browser sign-in belongs to it; an account the app does not name gets the key shape |
<!-- END GENERATED BLUEPRINT -->

#### AppModel

Directory: `Sources/NativeAgentFace/AppModel/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/AppModel/ -->
| File | Owns |
|---|---|
| `AppModel+ChatActions.swift` | Chat acts, slash-command mutations with their usage checked first, and typed admission receipts naming the accepted turn; a send holding a preparing attachment is refused; the body owns execution and settlement |
| `AppModel+ChatChoice.swift` | `ChatChoicePick`: a model, thinking level or Fast picked in any window or by a command, held from the pick until it is saved, so every composer shows it and waits for it; one checked write at a time |
| `AppModel+ChatPlace.swift` | The conversation the user is in, set by their own act in the frame it happens: each choice has one identity, and one passed over is not sent on; the one this window last held stood in as it opens, before the body is there, a new one no body had made yet asked for again under its id, and the usual one when that is gone, whose words stay with it (`standAhead`); one chosen while no body is there is simply where the user is; a new one under the id this window gave it, the body's answer that gives a conversation its contents or a refusal said there with one step back and its words kept, and everything typed or sent in a place moved in one call when it gets its real id |
| `AppModel+ChatRows.swift` | A conversation row as the user left it: one the body has not listed yet, a new title or pin at once and until the row carries what was saved, and a refused one kept with the reason and both ways out; every title in the window is read here |
| `AppModel+ChatSessions.swift` | Local drafts with attachments held from the moment they arrive, a failed or gone one remembered only while something holds it and replaced by its own name attached again, a conversation spoken in from here never the empty room until nothing sent stands in it or the body counts its messages, and a cleared conversation's marks and sent bubbles from before the clear forgotten, and composer compare-and-set calls |
| `AppModel+ChatState.swift` | Drawing selections and explicit body refreshes, one of a scope under way and at most one after it, shared by all who asked meanwhile, so no answer is older than its asking; mounted views hold observations |
| `AppModel+CountsFace.swift` | What waits on the user, and the one line for that or what is new, as the Mac face reads it, and per-control selections of panel freshness and statuses |
| `AppModel+Exports.swift` | An export shown by its name and destination from the user's choice until it ends, then its result or failure in the same notice, whether the export itself or the user's Check brought it; Make pieces and conversations alike |
| `AppModel+GraphCapabilityActions.swift` | Research commands consume typed body replies |
| `AppModel+HandOver.swift` | The one arrival of what the user hands over from outside the app, once the view they chose stands: the chat that floats over their app comes up ready to type, the HUD's own or Shotgun, the thing goes into the hand of the conversation it shows, files and pictures into its tray by the tray's own rules, a picture leaving with the thing it came with when another is handed over before a word was typed, and a question into an empty field only; while no conversation could be opened all of it is held at the place that waits for one, said there with Try again, and lands in the one that opens; `showWaiting`, where a press on what waits on the user lands from the menu bar, the Dock and Shortcuts |
| `AppModel+MacChatTurnPort.swift` | Renderer Stop requests naming the displayed turn; execution, continuations and turn settlement belong to the body |
| `AppModel+Onboarding.swift` | Onboarding commands and durable disposition readback through the body |
| `AppModel+PanelRefresh.swift` | Scoped body refresh acts and selected panel freshness presentation |
| `AppModel+PersonalitySelfImprovement.swift` | Persona forms and document refresh through checked body acts |
| `AppModel+Preferences.swift` | Preferences as the window reads and sets them: how the window looks shows the user's latest choice at once and saves it in order, keeping it with the reason when a save fails; every other setting shows only what is saved |
| `AppModel+ProviderCommands.swift` | Provider presentation and commands over FaceClient |
| `AppModel+Refresh.swift` | Checked refresh replies and user-request feedback |
| `AppModel+SchedulerActions.swift` | Desk creation through the body act owner |
| `AppModel+SentMessages.swift` | The one door everything the user sends goes through: where it goes, the conversation it waits for and whether its words may be a command are fixed at the press, with what the user held there, reserved at that press (`HandTake`) and kept by the message from then on, through a refusal, Send again and Edit; one ordered line per place for sends and clears; a reply typed into a notification goes the same way (`answer`), with the notification as what the user held; one sent while no body is there stands as sent and goes from the next window, once: a conversation's under its own id, a contact's only when it had not left this window; a command is refused; a message stands in its place's kept words before the composer lets them go, and keeps its id and place; its own receipt settles it, a page's ask bar, the question it answers and the made piece it asks about hear how the turn that took it ended (`hearEnd`), and one that did not go stays with its reason, Send again, Edit and Remove; all of a place's words and lines move together when it gets its conversation; the screen picture sent in one click, unless the user has left |
| `AppModel+SettingsFeed.swift` | Finished settings readers and checked act replies |
| `AppModel+ShellLayout.swift` | Checked shell layout selection from the layout face |
| `AppModel+TrustActions.swift` | Trust, backup and Mac control requests through the body dispatcher |
| `AppModel.swift` | Renderer selections, shared edit drafts, what each page's ask bar last sent and which helpers' composers write to the agent instead, each live pane's one session (`PaneSessions`), what the user holds in each conversation (`hands`), a retired pane let go by the sessions, the Work pane and the HUD at once, what this window last held (`picture`), and the pipe client's finished face values |
| `HeldConversation.swift` | `HeldConversation`: one conversation as this window holds it: the newest rows, and a stretch round each place asked for, each with their things and how many rows are missing before it, the lines above them, the row being written, whose last form stays, on disk too, until its saved one is here, and the user's place; where a message stands in the whole of it; it asks the body one question at a time, as it is opened, when the rows it kept are a stretch like any other and the newest page is asked for beside them, when the body says it changed, for more at either end of a stretch, for a place and for all of it, and when the last reader leaves keeps only the newest rows and those round the user's place |
| `HeldEdit.swift` | `HeldEdit`: what the user just set, shown in the frame they set it, saved after the edit before it and only while it is the newest, held until the window reads the value the body saved or a later one, or kept with the reason when it is refused |
| `HeldFiles.swift` | `HeldFiles`: the window's own files under the data root (`WindowPicture`), each written whole or not at all, and whether it landed said to the line that asked (`HeldLine`); one that cannot be read is as if it were not there |
| `HeldLine.swift` | `HeldLine`: the one writer of a set of the window's own files, draft writes in order, snapshots superseded by the newest waiting for that file, and whatever waits for a file that goes going with it; failure stays visible until saved, and whoever leaves waits for the same line (`landed`: whether there was something to write and all of it stands) |
| `HeldPicture+Conversations.swift` | The conversations this window holds (`HeldConversation`): the one asked for from memory or its file, the nearest read ahead, those lately open kept in memory until the Mac asks for it back, the rest on disk, a listed one's file kept and an emptied one's removed |
| `HeldPicture+Pages.swift` | Each page as it last stood, at rest (`PartFace.pictured`; Memories without the rows its search field stands for, `searchless`), kept as the user leaves it, read back off main, the newest as the window opens (`readPagesAhead`) and any other once as it is opened, held in memory (`HeldPages`), which is all a drawing looks in, and drawn while the body has not said what it holds now, which nothing read later replaces; a page kept for the user's own answers (`FaceFence`) is never kept here |
| `HeldPicture+Words.swift` | `HeldWords`: what the user wrote in one place and has not sent, with its files, what they held and the messages not known to have gone, and the pages following an accepted message to its ending; kept as it changes, brought back as the window opens: the open place's with the first frame, the others' read off the main thread, those with a message on its way first, a place already written in by then keeping what the user has there and its older words set aside; a message on its way sent again under its own id, as it was sent, so it goes once, and a command or a contact's said to be unknown, unless it had waited here untold; a place that was waiting to be made says so (`awaiting`), and only its words move to the open conversation; a file that is gone keeps its name where it was |
| `HeldPicture.swift` | `HeldPicture`: the one owner of what this window last held, kept in its own files as it changes and drawn as the window opens, before the body is there, and written only by the window that has the seat: one behind an earlier window draws it and takes the words and the user's place up once that one has landed them and gone (`takeUp`): the window around the conversation, each conversation (`HeldConversation`), the pages the window's press made of them, each page and place's unsent words, the words on a line of their own; a conversation gone from the list takes its picture and leaves its words, and a picture that is damaged is not drawn |
| `HeldShell.swift` | `HeldShell`: the window around the conversation as it is kept between two runs: which conversation was open, how the window looks, the places and the conversation list, without what is unread, running or working |
| `SentMessage.swift` | `SentMessage`: one thing the user sent, with one id, where it was asked from, what the user held as they pressed, what the agent's card showed beside their words then, every place that says what became of it (`followedAt`: that page's ask bar, the question it answers, whose place (`answerPlace`) also keeps the words typed for it, the made piece it asks about (`piecePlace`)), where its spoken words sit, whether it waits here for a body, untold to any (`waits`), and its one outcome; `SentMessageAct`: what can be done with one that did not go; `ComposerReadiness`: whether a composer can send and why not |
| `WritingNotes.swift` | `WritingNotes`: tells the body that the user is writing in a conversation, at the first key or the first sound, then the words each time they rest, and that the draft is gone once it is empty, sent or left; and holds the one thing the body says the words name (`named`), for the card, only while the draft still says that name. A note is only that: nothing waits for its answer and one that is lost costs nothing |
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
| `ChatClipboardAndAttachmentSupport.swift` | Picker, paste, drop and handed-over transfers held in the draft while the body validates them |
| `ChatComposerChrome.swift` | `ChatComposerTray`: the attachments a place's draft holds, on one row however many, drawn inside the composer's own box by `ComposerHand`; empty rooms that lead to a connection or a first message |
| `ChatComposerDraft.swift` | `ChatComposerDraft`: A place's text, why it cannot go as it stands, what was last said about it, a question offered to an empty field (`offer`), and its one dictation shared by every composer there. The first words replace the selection once character composition ends. Discard or an empty final gives back an untouched selection and its clip ranges. |
| `ChatComposerInput.swift` | `ChatComposerInput`: the composer of the main chat, the HUD's chat and a detached chat: the field with the files that go with it and what the user holds over it (`ComposerHand`, its height the box's growth), attachments, voice, chat settings, Stop and Send on one plate and its foot under it |
| `ChatComposerSettings.swift` | The chat settings row: one rule at every width, a short model name first, then the others leave whole, least needed first, worked out from each piece's own width (`fit`), a width belonging to the words the piece shows and measured once, as it is drawn or, left out, out of sight (`unseen`), so the row is laid out once, never tried whole at every length, and leaves out nothing that would fit, their menus opening from the model's; native menus, context receipt and view-held control requests with checked feedback; its Mac-control and conversation observations run only while its window is seen (ordered in and not occluded), its menu anchors and its registration as the composer `QuietSelfAdmin` serves only while its window is ordered in, and an admitted control request keeps its lifetime |
| `ChatContextFillBar.swift` | `ContextFillPresentation` window and percent words over the Shared usage, the ring's own words (`ComposerContextRing.words`) said in one place; missing measurements remain unavailable |
| `ChatPlatformAdapters.swift` | Chat platform adapters: attachment drops with mounted-page visibility |
| `ComposerContextReceipt.swift` | Shared receipt rows and demand-read context disclosure from the body |
| `ComposerControlCommand.swift` | Checked native composer requests retain their conversation and real body result |
| `ComposerField.swift` | `ComposerField`: the one text field every chat composer writes in, one draft per place, with its keys and the slash list growing up from it; `SlashSuggestions`: what the leading word matches, computed once, its marked row kept while it still matches |
| `ComposerHand.swift` | `ComposerHand`: a composer's field with what the user holds in the conversation it sends to on one quiet line over it, inside the same box: words while the field is typed in, a thing taken by name or from another app at once, a picture as itself; pressing the line goes to its place, or opens the made piece it names, a thing from outside has no place to go to, × lets go, and it comes and goes with the box's own height. Over that line stand the files that go with the message (`files`, the place that holds them, nil where the recipient takes none), and what is dropped or pasted here (`composerTakes`) joins them |
| `ComposerKeys.swift` | `ComposerKeys`, `ComposerEditor`: the text editor behind the focused composer: Tab, slash, Shift-Return and attachment paste, undo that stays with the conversation it was typed in, the range each edit touched reported to the draft while it holds spoken words, the selection speech replaces and Discard gives back, its suggestions closed when Escape comes to it (`FaceEscapeUser`), Page Up and Page Down turned to the transcript of its window and Up in an empty field to the newest words the user sent there (`reads`), the keys typed over the transcript of its window, the first one and dead ones too, once the caret has come to it (`come`), a waiting draft never left selected whole when the caret comes to it (`keepWords`), a question the field was offered selected whole once its window has the keys (`takeOffer`), word to the draft when a character being composed is done, and the words still being heard drawn quiet |
| `ComposerModelPicker.swift` | `ComposerModelPicker`: the model's menu: one searchable list of every model with its provider beside it, a pick shown at once and marked while it is saved, and every other chat setting under it, so a setting the row had no room for is still one step away; `ComposerModelChoice`: one model of one provider |
| `ComposerSend.swift` | `ComposerSend`: Send, always Send, and Stop beside it in a place of its own while a turn runs, the same pair in every composer; `ComposerFoot`: the one line of constant height under a composer that says why its words can't go, what an act on it came to, and where else a turn runs |
| `ComposerShellState.swift` | Mounted menus, the model picker and context receipt, the conversation this window composes for, Trust confirmation and ordered composer control requests |
| `DictatedSpan.swift` | `DictatedSpan`: the selection awaiting speech, then where the recording sits in the draft, with each edit held against its audio range across revisions and through Send; `EditedRange`: the range the editor says was edited, several edits read as one |
| `FaceComposerFocus.swift` | Accessibility identifiers for mounted native composers |
| `FaceDictationObservation.swift` | Mounted dictation feed and delivery to the active input; dictation ends, its words kept, when the body has gone |
| `FaceVoiceInput.swift` | Operation-scoped renderer dictation actions and readback; what the microphone is doing, how loud the voice is, listening only once the body confirms it and closing until the body has released it |
| `HeldControlSize.swift` | A native control sized once per text size: its ideal size is measured the first time it is asked at the text size its surroundings carry and answered from then on, and it is placed at that size, so a question from above never reaches the platform control or looks a font up |
| `QuietComposerCommands+Presentation.swift` | Feed-only composer labels; window card call endpoints |
| `SlashCommandMenu.swift` | The slash commands the leading word matches, the marked row kept in view |
| `UnsentSpeechStrip.swift` | Words said into this conversation that were not sent: the real reason, the words to correct, Send and Discard, apart from the draft; a correction, a send or a discard that failed says so here and the words stay |
<!-- END GENERATED BLUEPRINT -->

#### Connection

Directory: `Sources/NativeAgentFace/Connection/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Connection/ -->
| File | Owns |
|---|---|
| `ApplicationLifetime.swift` | Scene mounting and navigation: a page asked for is gone to (in the HUD, on the chat, page or kept pane), quietly or brought forward, with a receipt read from what mounted. The morning offer alone stays on the HUD card |
| `FaceAwake.swift` | `FaceAwake`: holds one activity while any window or HUD panel of the window process can be seen, so macOS never naps a HUD that is on screen behind another app |
| `FaceCallRouter.swift` | Renderer reverse-call dispatch and the applied-frame page capture callback |
| `FaceHitches.swift` | The window's record of each main run-loop pass longer than two frames while it is seen: how long, how much of it the thread worked rather than waited (`cpu`), what it waited on when that was most of it (`waited`: the processor, pages from disk, or another process or lock), whether it was handling or drawing (`stage`) and the event it was given (`event`), its page, key state, launch phase, whether a sheet's own motion ran inside it (`sheet`), the work it was doing, and what the user or the window was moving in it (`moving`: a pane or window moved, sized, gliding or appearing, a fold, a scroll), written to the link record off main |
| `FaceReports.swift` | Ordered scene and Inspector reports from renderer lifecycle events |
| `NativeAgentFaceApp.swift` | Copied window bootstrap; its only agent owner is the inherited pipe client; it draws what the window last held while it connects, and goes on drawing what it holds when its body has gone; it goes only by the user's quit, its body's word that the user quit, or a new window's ask (SIGTERM), each once what it holds has landed on disk (`go`, `HeldPicture.end`); an accessory until it has the seat (`WindowSuccession`); its Dock icon's menu asks and shows what waits on the user; started only to carry something (`comesQuietly`), it opens no window until one is asked for |
| `NotificationAnswers.swift` | `NotificationAnswers`: what the user did on a notification that this window heard, handed on once the body is connected; words they typed are kept in this window's own preferences from that moment until the body says it has them, and handed again when the window next opens |
| `PipeFaceClient.swift` | Renderer act correlation, an act made before the pipe is open sent once it is, frame application and body-call dispatch over the inherited pipes; the body's last word (`leaving`) and its end, after which what it last said stays drawn, every act in flight ends with its effects as they are known and a new one is answered at once that the body is away |
| `PresentationOccurrence.swift` | Connection-bound optional presentation, answered once by the initiating control and journaled until acknowledged |
| `RendererProtection.swift` | Whole-renderer protected windows, lifecycle notifications, ordered acknowledged publication (one report under way and at most one after it, read as it goes, so a window being moved sends where it is and never where it was) and the HUD panels that yield to the agent's pointer, only those it would press on, each put back at its own depth when it is done unless it closed meanwhile |
| `WindowAway.swift` | `WindowAway`: a window whose body has gone. It waits until the system lists that body no longer, since an app opened before then goes to the dead one; a body that said it is being replaced comes back by whoever replaced it, and one that ended without a word is opened again from here, unless it ended before its launch had finished (before it took this window's attach) twice running: then the line says so and has the button (`startAgain`). A later body that comes and goes while no new window stands counts the same way. The user's quit meanwhile goes to the body that has come since (`quitNext`). What the window says of it (`line`) shows after a second without a body; that second decides nothing |
| `WindowSuccession.swift` | `WindowSuccession`: one window taking over from another, one way whoever ended the last body: a new window whose app's earlier window still stands is an accessory, laid behind it at the same frame, and once its own first frame has been drawn it asks the old one to land its files and go, waits for its process to end, and only then has the seat (`seated`): the unsent words and sends, the Dock icon, the keyboard if the old one was in front, and after that the body; with no window standing it has the seat from the start. What the old one leaves beside its files: the place its main window was at and whether the small chat had the keys |
<!-- END GENERATED BLUEPRINT -->

#### Design

Directory: `Sources/NativeAgentFace/Design/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Design/ -->
| File | Owns |
|---|---|
| `AgentActivity.swift` | `AgentActivity`: the one reading of what the agent is doing, from the turn's face, the user's own draft, the Desk's waiting flag and the turn clock, that the mark, the turn line, the Presence card and the glow each express; it turns still at one scheduled instant, the same everywhere |
| `AgentMarkAlive.swift` | `AgentMarkAlive`: the agent's one living mark, the same everywhere it appears; eases between states and gives at each key and with the voice of the draft it hears, moving only while its window shows; `AgentMarkWindowWatch` reports a view's `WindowPresence` (window ordered in, and seen: ordered in and not occluded) |
| `AgentMarkField.swift` | `AgentMarkField`: where the living mark's light stands at one instant, one light field (halo, core, orbiting motes) shaped by `AgentMarkUniforms`, a plain pulse below the field's floor, and every tunable |
| `AgentMarkLight.swift` | `AgentMarkLight`: the living mark on Core Animation layers (halo, core, motes, the small mark's ring), each frame moving and fading them and drawing nothing, so the mark never holds the window for the screen, and one spring that a key kicks and the voice holds up; its frames run only while it moves |
| `AgentMarkUniforms.swift` | `AgentMarkUniforms`: the living mark's field values for each kind of the agent's activity, and how they ease toward one another |
| `AlivePageKit.swift` | Shared page styles (the window's `.mac`, the HUD page's `.hud`, whose section headings step in to their content's edge, the agent's HUD pane window's `.hudPane`, its face's rows on the pane's own edge and its sections one sheet, as far apart across and down as the pane's own inset, and `.hudLevers`, its strip's levers in the bar's quiet worded control with no hover band, each handing faces the house figure and caption type (the window's its page title and line too), the shell's calm, trouble and needsYou inks on the window and the glass inks on the HUD and the HUD status well), native header and accessibility-aware card surface; `macFaceStyle()` also hands a face the shell's three word inks |
| `MoodTint.swift` | Feed warmth drives local display damping; window visibility owns the animation timer |
| `NativeAgentDesign.swift` | Shell layout values and shared surfaces: the house inset, glass surface and sheet ground, the `shellCard`, `shellPlate`, `shellControlSurface` and `quietCard` recipes, the page column, the waiting dot (its breathing halo a layer animation, never a main-thread frame), and the room's sheet and lamp |
| `NativeAgentDesignTokens.swift` | Mac values: `NativeAgentShell`, the shell's names for the shared inks and washes (`NativeAgentMaterial`) with the grounds, fills, lift and scrim only the Mac has, the card palette with its sheet ground one rung below, `QuietCard` for SwiftUI and AppKit, the `ShellRadius` ladder, `ShellSheetSize`, page metrics and the `hair` spacing step; the rest of spacing lives in Shared |
| `NativeSearchField.swift` | `NativeSearchField`: NSSearchField bridge at the label role, following the Mac's text size, that publishes text edits and its clearing, takes the keyboard when `focus` moves on, hands Return on where a caller takes it (`submits`) and is turned off while its view is disabled |
| `SheetCloser.swift` | A sheet's frame and way out: `ShellSheetHeader` (title and a Done word with Esc, no drawn rule under it; in place, its title and Done handed to the stage's bar), `shellSheetFrame(_:)` at a `ShellSheetSize` (in place, the stage's room with no minimum; a system sheet opened inside a stage, no wider than its room), and `closable(_:)` for a headerless sheet: the one close glyph, Esc, and a click anywhere outside it |
| `ShellControls.swift` | The Mac's control treatments: `ShellInk`, the three inks (text, quiet, faint) and the two status inks (trouble, calm) as one style that takes the HUD's own white levels and the glass's status inks wherever it is drawn on HUD glass and the shell's inks everywhere else, `.shellFocusRing(_:focused:)`, `.shellPlain` words, `.shellGlyph` glyphs and `.shellRow` full-width rows with an inset fill (quiet ink that lifts on hover, a fill on press, eased unless Reduce Motion is on; inside the HUD a wash of the HUD's ink for both), and `ShellCloseGlyph`, the one close glyph for bars too tight for a word |
| `ShellStates.swift` | The Mac's two waiting faces: `NativeEmptyState` (a title, a line, at most one `ShellStateAction` and one way back, which may carry the own-control name the agent rings it by, at an inset its column chooses) and `ShellLoadingState` (a small spinner, still while its page is hidden, and what is being read), both in the word inks the HUD turns to its own |
| `ShellType.swift` | `ShellType`: the Mac's type scale from caption to page title (and the agent's name in the page title's serif) with its AppKit twin, scaling together with the Mac's text size and an optional reader zoom, plus the older system-style roles at their exact recipes; `NativeAgentFont` names those older roles (the widget's type) |
| `ThinkingGlow.swift` | `ThinkingGlow`: leaf-layer working shimmer and composer rim lit while the agent's activity thinks or acts (and, for the whole turn, writes), giving way when reply text begins, when it needs the user, stops or turns still |
| `WindowHaze.swift` | Mac window haze palette, controls and shared `HazeView` presentation |
<!-- END GENERATED BLUEPRINT -->

#### Desk

Directory: `Sources/NativeAgentFace/Desk/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Desk/ -->
| File | Owns |
|---|---|
| `AppModel+DeskReply.swift` | A Desk item's Reply pressed in any window (`takingReply`): the question that waits there, read from the waiting list at the press, is taken to where it can be typed; one an approval owns opens that approval; an item that asks nothing is held by its title, and one no longer on the Desk is refused where it was pressed. `bringTyping`, the one way a thing asked about brings the caret: into the window's ask bar and that bar's own hand, else the conversation's composer and the conversation's hand, else the chat opens with it held; the chat's draft is never touched. `answerNote`: what became of an answer, under every row that asks that question and under the opened item's Reply, until the question leaves the waiting list or asks something else (`hearWaitingList`) |
| `DeskDebugPanels.swift` | Finished body Desk diagnostics, read once opened |
| `DeskFaceEditors.swift` | The shown Desk's editors, its note form shared with search and its Find item request for the window or HUD palette |
| `NewDeskTaskSheet.swift` | Shared task form with retained drafts, field validation and owner settlement |
<!-- END GENERATED BLUEPRINT -->

#### HUD

Directory: `Sources/NativeAgentFace/HUD/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/HUD/ -->
| File | Owns |
|---|---|
| `ConversationPaneView.swift` | One of the agent's panes: the shared FaceView over its page slot and door, its leaves drawn as a page's are, its line a caption directly under the bar's or tab's title and above its sections, which scroll above its levers held as a fixed strip at its foot that no filter hides (under a bar that carries its title and Close, the strip draws neither, its levers in the bar's own quiet words, and every part of the face starts on the pane's one inset, the first a row-gap under the bar, its drawn structure changing (a section, its block's kind, its rows or the columns) crossfading in place in a HUD pane unless Reduce Motion is on, while it tells its host its natural height for the presentation it draws: the face's full height, at least one row, with the strip and insets, once the body and the strip of that revision have each measured at one width, with that width), each act through its door told to its host as the user's touch, the live pane only while it is out to this host, else its still, taking no input and asking for no reads, its session the pane's one (`PaneSessions`, so drafts, selection, folds and scroll go with the pane between its hosts; made only while its slot holds the pane, and a private one when drawn offscreen or once the pane is gone), its scroll position held there as a page's is, the presentation it draws handed to that session while it is the host that took the pane last (so Send, Keep and asks set the pane's pending edits first) and, when it is on screen, named to `PaneLook` as mounted, a link on it followed as a page follows one (an approval opening its detail sheet) and one that fails said in place, and what keeps it from drawing (its reader refused, or its face not ready) told to its host with the revision, its end told to its host with the page it was kept as, if it was, its last face held while its host lets it go; a HUD pane window and the Work pane's Pane tab host it |
| `HUDController+Chat.swift` | HUD chat sizes, placement beside the card, folding, keyboard handoff and the link to the first waiting answer. Only a summons or an explicit show opens chat. |
| `HUDController+Clear.swift` | HUDDesk reads the front app’s windows for placement. A pane opens in the nearest free spot clear of the pointer, other panes and those windows. |
| `HUDController+Exposure.swift` | Screen, sleep and overlap evidence for transcript reading and for watch lines on the card and in the opened view. A line counts only while uncovered and the user is at the Mac. |
| `HUDController+Folding.swift` | A pane put aside without closing it: folded to an orb at its own spot, its content kept and told it is out of sight, the keyboard it held handed on and, when the user unfolds it, taken back, and unfolded into the same view, scroll, words and focus where it stood; what Escape does, nearest first (the drag, resize or arranging, the sheet of the window it was pressed in, then `FaceEscapes`' one order, open places, and folding that window last, or putting a view that came out of the card back in it, a field that is typed in having first say); and what each pane calls itself, the page it reads (`ownPage`) and whether something in it waits on the user |
| `HUDController+Moving.swift` | The one place that decides where a pane goes: a hand's drop or resize, a key or menu, and the agent all come through `move`, which asks once whether the pane is held (a locked layout holds it against everyone, the user's hand against the agent) and says why, fits size and origin to the display it lands on, writes the pane's standing and saves it once; what the drawing's height, a display that went or a smaller room makes of it is worked out from that standing (`drawn`) and never written back, so a display that returns brings its panes home; a small chat let go beside its card is the card's again, one sized where it is bound to the card or an orb takes the size there at once; a view out of the card is drawn beside it until the user's hand moves or sizes it, which takes it out for good; and the panes' depth, the user's: raised by a press, a first showing or a new place, kept in the layout and put back in that order (`seat`) |
| `HUDController+Own.swift` | The agent's pane windows (`framePane`): one closed or tossed with its place forgotten, unless it went back into its conversation; one that rests in the card given no window, only its line there (`HUDController+Watch.swift`); one already up given its new drawing where it stands, moved only by a place or size it was not given before (`asked`, which only spots a repeat; what this very call was granted is what it answers as `accepted`), through the one decision (`move`), and brought forward only by that; a new one ordered in unseen at its real width, waited for until its drawing is measured or cannot come, then placed once at its real height with one reading of the desk, which the answer reuses, and shown, yielding to a resting pointer, an ask that replaces it while it opens taking over what it asked (`HUDPanel.Opening`), one cancelled while it is measured leaving nothing behind, or for a quiet return where and how deep the user left it. Its height follows its drawing (`hug`, `hugged`) until a height the agent gives or the user's resize makes it exact: between one row and the lesser of 70% of the display and the room up to the nearest other pane in the way it grows, scrolling inside past that, a drawing's height credited only to the width it was measured at; whether the user has hold of one whose showing is leaving, asked again when they let go (`owes`); a pane's standing and depth forgotten when it is retired, its window up or not (`retired`); the room it answers with, and a kept pane's own window and glass |
| `HUDController+Page.swift` | What the HUD's page and Work panes show: a place chosen, peeked from the places while the pointer is on them (chosen from anywhere else it is the page, and stays) or navigated to by the user or the agent, and their closing; a folded page is never peeked into |
| `HUDController+Palette.swift` | One HUD search, centred on the typing pane's screen, holding the previous place until navigation and returning focus on dismissal |
| `HUDController+Places.swift` | The places' hold: the card, its places and their peek are one held thing, judged from live state each time something that can change it happens (a pointer move, any press or release, a panel resigning key, the app resigning active, a Space change, a popover, sheet or window closing, a field ending editing, the card or the peek moving, resizing or closing, a display change, the unfold finishing): held while the pointer is on them or on a window, popover or sheet of theirs, and judged afresh at once; otherwise one 0.3 s grace deadline is armed, which on firing closes the places unless the pointer came back, a press is in flight, a field in the peek is being edited, a popover or sheet of theirs or a destination in place on one of them is up, or the pointer is still moving on its way from one toward the other (then it is armed again); places opened with the pointer off the card (an accessibility press) are kept (`placesKept`): no judgment or grace closes them, a place chosen from them becomes the page and folds them; a press outside closes them at once, as does Escape in its turn (`HUDController+Folding.swift`); the controller keeps one stage per pane (`sheets(_:)`), gone with its window: while one holds a destination in place, or the page is folded, a hover cannot replace the page under it, and only a pane that closes ends them; they unfold out of the card and fold back into it on the glide, the peek leaving from the same frame; while Agents or Helpers glide open or shut inside them, or the card's own lines come and go, the card's window is held at one height owned here (`holdPlaces`): never lower than the surface now plus every moving fold's remaining growth, released only when no fold is moving, so the surface grows and shrinks from the card's edge and the window settles once; inside means inside the surface as drawn (`placesGlass`: the reported frame cut to the card and the unfold), never the room a held window keeps, and any change to that surface settles the clicks again in that frame (`placesReshaped`) |
| `HUDController+Placing.swift` | Where a HUD pane with no standing goes: its default place or beside the card (Work then to the free spot nearest there, `drawn`), inside the display it is on; the sizes a pane opens at; which way a pane that sizes itself grows, and its window kept on that edge as its content resizes; and what fits a frame to a display |
| `HUDController+Watch.swift` | Live watch lines on the card. A press brings out one measured view until dismissed or taken out. Only the showing drawn answers a dismissal. Done and calm lines count as read while in sight. |
| `HUDController.swift` | `HUDController`: HUD mode entry (telling the body it is up, so the panes out on the desktop, those resting in the card and those kept until closed come back, each opened quietly where and how deep the user last left it) and exit (a carry ended, the body told, and the Work pane turned to its Pane tab when a pane out of the open conversation showed in its own window, so the pane continues there); the panes' panels, each made, set down (`stand`), brought forward (`present`), put away with all it holds (`putAway`: it only leaves the screen) and let go (`close`: its destinations closed first, its window and view gone once it has left, a leaving page or Work pane drawing what it showed until then), all through `HUDMotion`; the chat's panel made and placed as the HUD comes up and closed only with it; the windows that have had the keyboard, in order, each gone from that with its window (`keyed`); what the HUD holds while it is up: every pane's standing and their depth, read from `HUDLayout` at entry (an unreadable record, bytes that do not decode or a value of another type, left untouched: entry locked with the chat away, said on the places, nothing written until a clean reopen), the chat, the page and its peek, the Work pane, the places, and the views resting in the card with the one out of it, each owned by its own extension; the HUD's glass look (the standing `nativeagent.hudGlass` preference); and the app's notices its owners judge by: windows moving, resizing and being covered, the transcript's own layout, displays, Spaces, sleep and the app in front |
| `HUDDrag.swift` | `HUDDrag`: one move of a pane by the user's hand, from its bar, its orb or a view carried out of its conversation, from the lift (a move past the slop, or a second's hold) to its one end: it keeps only the newest point and draws the ghost and the pane together once a frame on the display under the hand, with one haptic tick as an edge first takes hold; let go, it hands the exact point's magnet to the controller's one decision (`HUDController.move`), cancelled, the pane goes back to where it stood; a press that moved nothing claims nothing. `HUDGripView` marks the part of a pane that can be taken hold of, asked by its panel at the press; and the ghost's own window |
| `HUDGlass.swift` | `HUDGlass`: the one material every HUD pane and every surface inside one is drawn in (a ground, resting sheen, a 1 pt rim), coated by the look in force (`Coat`: today's black at 0.67 with a white sheen and rim when no look is set, else the legible ground `GlassLook` draws, its rim, sheen, lifted outline, shadow and status well taking their colour from it, crossfading to a new look unless Reduce Motion is on), with depth by state (flat at rest; the surface under the pointer in the pane that owns the click risen a hair; deepest while lifted, its outline concentric with the glass; set down from raised to rest over the glide), each surface's rim lit at its point nearest the pointer (`HUDGlassFeel`, the pointer in the pane's own coordinates, read by that highlight alone: depth follows only which surfaces the pointer is in, `under`, the pane's ownership, the lift and the set-down), animating only while its window is shown and Reduce Motion is off, the look's solid ground under Reduce Transparency and in offscreen reads, one plain white 1 pt line under Increase Contrast, the resting rim under Reduce Motion; the words' dark edge (`hudInk`, today's faint halo, deepening and widening with a clearer look as `GlassLook.edge` says, the edge the legibility law counts on), their white ink at three levels, the third no fainter than the second so every word on the glass keeps the legibility law's 4.5:1 (`hudWords`, for a live pane, its drawn capture and a view the transcript hosts on the glass alike, a no-op when off so a hosted view keeps its identity and state as the HUD comes and goes, naming the secondary level as the drawings' quiet ink so a chart's or canvas's captions and a pane's title wear it exactly; `plateWords`, the shell's own inks again on an opaque plate the glass carries, such as a card or an attachment chip) and a dark well that keeps status words legible over any desktop (`hudStatusWell`, at least as deep as the words' edge, nothing outside the HUD); a surface carried by the glass around it (`hudCarried`, the presence card inside its places) draws none of its own |
| `HUDLayout.swift` | `HUDLayout`: the saved HUD layout (each pane's `HUDStanding` by its key, the small chat's own once it has been moved, the panes' depth from back to front, the chat fold, the lock), read and written with only the panes that exist (`trued`), and `HUDPage`, what the page pane can show |
| `HUDMotion.swift` | `HUDMotion`: the one motion every HUD pane shares, releasing a presentation read when arrival and unfolding finish or the panel leaves, its springs and scales in `NativeAgentMotion`: arriving and leaving in place (arriving, a fade and a scale that lands just past its size; leaving, the same on the glide; the chat instead growing from the side of its pane nearest the card and going back into it; a plain fade under Reduce Motion, ordered out only after), a new pane waiting unseen while it is measured (`wait`), folding to an orb and back (`fold`: the pane's drawing shrinks into its own corner as the orb comes up, its window then only as big as the orb; back, the window whole at once and the drawing springing out of the orb), the magnet, which fits the size as well as the origin and keeps the point under the hand, and settling to a frame (a size change eased on a still stage, staged once over its whole reach; a glide retargeted mid-flight keeps its animator and stage and carries its speed, but one that was only moving and is given another size begins again on a stage; a glide to another display handed over there with a short fade, `handOver`, never through a stage as wide as both), telling the controller when a pane has landed or arrived; the same animator unfolds the places out of the presence card and folds them back |
| `HUDOrb.swift` | A folded pane in one circle of glass: the living mark for the card, a composer with a stroke for an unsent draft for chat, a still white dot on both for an unread answer, a pane's own line under its own demand or its title, the rim teal only while something waits on the user, moved by the same grip and unfolded by one click |
| `HUDPaneBar.swift` | `HUDPaneBar`, the one bar over a HUD pane, 44 points tall: what the pane shows leads it (a place's tabs, `ShellSurfaceTabs`; a contact's or helper's name line; else the pane's title, a header in the glass's secondary ink) on the pane's one 20-point inset, with the grip, a double-click that folds, and the pane's acts as its menu and VoiceOver actions; `HUDBarControls`, the words at a bar's end (Fold and Close, the chat's Small and Fold), seen and pressed while the pointer has the pane (`HUDGlassFeel.owns`), the pane has the keyboard or VoiceOver is on, and otherwise faded where they stand and taking no width, so only what leads the bar gives way and the bar's height never changes; and the bar of a destination in place (`PageSheetStage.hud()`), worded Done, always there, its title wrapping whole |
| `HUDPaneCommand.swift` | `HUDPaneAct`: everything the hand does to a pane, by name, for the pane's own menu and VoiceOver actions (`HUDPaneActs`, on its bar and its orb) and for the command palette, where a query naming one lists it for each pane that can take it, by the pane's own title; each act goes through the one decision a drag and a resize do (`HUDController.move`), a locked layout leaving only folding and the chat's own two sizes, each the way back from the other (`whole`, `small`) |
| `HUDPanel+Resize.swift` | A pane's size under a hand or the keyboard: an edge pressed claims nothing until it moves, then stages only the strip that edge can reach on its display and draws the newest size once a frame; let go, the frame goes to the controller's one decision, Escape puts back the frame it began with; and arranging by key (`arranging`): the arrow keys move the pane, with Shift they size it, Return keeps it, Escape puts it back; the edge resize yields where a showing knob is under the pointer |
| `HUDPanel.swift` | `HUDPanel`: one clear-glass panel per HUD pane, the agent's own panes each one by its key; the panes typed in (chat, page, Work, the agent's panes, the command palette) are app windows a click activates, Presence is non-activating; drawn at the presence (opacity and scale of glass and content) and on the still stage `HUDMotion` steps it through; its first look at a press: an edge resizes (`HUDPanel+Resize.swift`), the grip under it takes a drag (`HUDDrag`), and the hand's end (`endHand` keeps what it did, `cancelHand` puts it back, `dropHand` lets go as the window leaves); a press or key brings it forward in the user's order; keeps its pane's real bounds on screen (`paneBounds`, read once per real change of its frame or stage) and `HUDTouch`'s cached hit area for it (`touchRect`, cleared with them); tells its glass (`HUDGlassFeel`) the pointer in the pane's own coordinates once per display frame while the pointer is within reach or its glass is still lit, except while an edge is held, whether it is shown, and when it is set down; marks itself handled once the user's hand has moved or resized it or acted in its pane; it holds the drawing its pane last reported (`Drawing`: its natural glass height, the presentation revision and the width it was measured at), the revision it cannot draw and why, and whoever awaits a show's settled height (`drawn`: settled once that revision's drawing at the pane's own width has been hugged, or at once with the plain reason it cannot be: replaced by a newer show, already known undrawable, folded, its height fixed, closed or cancelled); its root draws the pane or, folded, its orb (`HUDLift`), the pane's content kept and told it is out of sight; keeps the field that had the keyboard and its selection while it is put aside (`keepFocus`, `returnFocus`); moves onto its still stage and off it without its pane changing size, being sized for as long as it stands there, by the user's edge or a glide (`isSizing`), and tells its views once as it steps off (`HUDSized`), however the sizing ended; and puts the knob (`HUDScroller`) on the scroll views of a subview added to it |
| `HUDPanes.swift` | The HUD pane views: presence card with its places unfolding out of it as one surface (the card's own carried by it; two controls, its mark opening the chat and the rest of it the places, named Places to accessibility with whether they are open, its accessibility escape folding them and accessibility focus returned to it when kept places fold; the view modes a row beside Lock layout, itself a row on the shared row button, with a line under it while the saved layout cannot be read; the place marked the one the page pane shows, a peek's before the kept page; Agents and Helpers unfolding and folding inside it, `HUDPlacesFold`: their rows measured, the card's window held while the fold's height and words are driven from their live values on the animator and glide the places' unfold uses, a cross-fade under Reduce Motion) and, as Simple's card does, the newest question waiting on the user on its line, which opens that question's own detail, the lines of what rests in the card under it (`HUDWatchLines`, coming and going on that same fold, and under them the one line while no body is there, `HUDAwayLine`), the first waiting answer in the open conversation told to the HUD (`HUDReplies`); chat with a reading position per conversation, its bar only at full size, a quiet strip at its top when small that moves it, and small's own Open under the pointer (the one reader of a message reveal while shown, which opens it full, its composer seen as hidden while away), the app's notices over it, the restore failure with its retry when no conversation is open, its conversation menu (New chat first, the open one ticked), Small, which gives the card its chat back as a double-click on the bar does, and Fold (an approval waiting on the user takes the menu's place); the page, the Work pane (a thing looked at, shown only for the open conversation and closed when the conversation changes, Make or Sense) and the command palette (the shell's one `CommandPaletteView` on one pane glass); and each of the agent's pane windows: a live pane, a still that takes no input until the body says it is out to the desktop or it came out of the card, and closed when it goes back, whose Close is its own Close lever's tap and the control `pane close` names (a view out of the card says Put back there and goes back), or the page it was kept as, whose Close hides it; one whose shown presentation turns leaving is closed through that same Close as soon as the user has no hold of it (`HUDController.owes`), once for the revision that turned leaving, a refusal shown on the pane; it tells the controller, as the window it draws in, the presentation its slot publishes and its drawing: its bar's and its body's heights once both were measured for that revision at one width; a live pane's glass its own look over the HUD's when its presentation carries one, a kept page's the look it was kept with; all under one bar (`HUDPaneBar`), led by the place's tabs where it has them and by a contact's or helper's own line over their thread; the page, the chat and each of the agent's panes stage a destination they open in place on the stage the controller keeps for that pane (`PageSheetStage.hud()`) |
| `HUDScroller.swift` | `HUDScroller`: a scroller on the HUD's glass is a knob, never a track: no slot drawn, a slim capsule of white ink edged in black at the deepest the words' edge reaches (`GlassLook.haloMost`, so it reads at every clearness; it does not follow a pane's own look), opaque white on an opaque edge under Increase Contrast or Reduce Transparency, along the knob AppKit places, centred in a lane of its own width; the transcript's scroll view gets `HUDTranscriptScroller`, its own `TranscriptScroller` (whole-conversation place, thumb and seek, its controller carried over) drawn as the same knob; each knob is put on once, has the scroll view hide it while its content fits and, under the user's Always setting, holds the scroll view to the legacy style even where its maker asked for overlay, so the knob stays while the content overflows, its lane taken beside the content (overlay, the system's choice otherwise, shows and fades it over the content); a subtree added to the pane's hosting root is walked once as it is added (`hold(in:)`), and after that `HUDScrollerWatch` notes each scroll view still owed its knob when a view in it changes frame or scrolls, and the root's next layout settles only those; a scroll view a descendant inserts already at its final frame keeps the system's scroller until something in it moves or scrolls; `grabbed(at:in:)` says the pointer is on a showing knob, asked of the knobs put on, never by walking the pane, so the pane's edge resize yields there |
| `HUDStanding.swift` | `HUDStanding`: what the user would want back of one pane: its spot (`HUDSpot`: the frame they like, the edges it is snapped to, the display by its own identity and that display's usable room when it was chosen), its glass, whether its size was given, whether it is folded, and its orb's own spot until the pane is next moved whole. The frame on screen is worked out from it and the displays there are now (`placed`): exactly the frame while the display's room is unchanged, else its snapped edges and the same share of the free space on every other axis, a height that is not the liked one kept from the edge it rests on, all of it fitted; a display that is away borrows the pane to the first display and nothing is written back; a record from before displays had an identity goes by its display number, else to the display its frame lies on (`home`) |
| `HUDTouch.swift` | `HUDTouch`: what is drawn takes the click and nothing else does: a pane takes clicks as it stands, so one that lands before the pointer's move is heard is the pane's and never the app's behind it, and passes them while the pointer is over its margin (Presence over its surface as drawn, `placesGlass`; an orb over its circle as drawn this frame; the 3-point reach past the glass is only a pane's that has edges to resize); settled in the frame an edge moves, under a still pointer too: a pane moving, growing, folding or changing depth, the places unfolding or folding away, a Space or a display change, and held off only while a drag has the pointer; a pane the agent sets down under the resting pointer, and one that grows or glides under where the pointer already was with no button down, passes clicks until the pointer leaves it; one pass settles which windows take clicks and which pane owns the click (`owner`: the frontmost pane under the pointer that is not passing clicks), against each pane's cached hit area (`HUDPanel.touchRect`) and the panes' window order cached until it changes, and a pane that owes its leaving is asked again after each; each move, each press or release of any button (a press with the window it landed in) and an unmodified Escape with its window reach the places' hold, a view or a row being carried follows each of them first (`ViewCarry`, `RowCarry`), a drag whose button is found up ends (`HUDDrag.buttonsUp`), the pane the left button went down in is kept as where a drag of what is in it began (`pressed`), and each press reaches the command palette, which a press outside its glass closes; once per display frame, one pending update at most, it publishes the owner to each pane's glass and the latest pointer to each pane within reach of it or still lit |
| `HUDWatch.swift` | `HUDWatch`, one view resting in the card (its page, and whether its slot has said it rests there), `HUDWatched`, what the card reads of it (its showing, title, line and where it stands), and `HUDVisit`, the one view out of the card at a time: opened by the user, the showing its window draws, the tone that showing came out for (none until its line is read), and whether the user has taken it to stay |
| `HUDWatchLines.swift` | The card's own lines, under what the agent is doing: a reply not yet reached, opening at the answer, then a line per view that rests there, its title and what it says now in the card's ink (what turned first, then the order they were asked in), past three the rest folded into a count that opens in place; the lines come and go on the one glide the places' folds use (`HUDPlacesFold`), and while the pointer is on the card only what the user asked for there adds, removes or reorders a line, the rest standing when it leaves; each read under a demand of its own that is no look (`FaceDemand.line`), drawn or folded, and told to the HUD with which results fit whole, a clipped completion giving way to a fresh one; a click opens the view and puts it back, its menu takes it out or stops the watch |
| `PaneSessions.swift` | `PaneSessions`: each live pane's one `FacePageSession` by its page (drafts, selection, folds and scroll), held by `AppModel` so the pane continues between its conversation, its HUD window and the Work pane's Pane tab; made only while the pane's slot holds it, so a host still drawing on its way out never makes it again; the host that mounted it last presents it (only that host hands the session the presentation it draws, so a leaving window still drawing never writes over the host that took the pane; a host presenting a face takes a pane no host presents), and its leaving clears the presentation; retired when the face feed removes the pane's slot, mounted or not: its presentation cleared first, so a waiting edit settlement wakes, then the session and its presenter dropped |
| `RowCarry.swift` | `RowCarry`: one drag of a row by the user's hand from the pane the button went down in to the desktop: past the pane's own glass a ghost shows under the pointer where the row would stand; let go there, or taken out from the row's menu, the body shows what the row is as a view in the conversation, taken out by the user, and its window opens there (`stand`); let go over the pane it came from, Escape and the HUD closing end it with nothing taken; a button found up ends it where the pointer is; one the body refuses says why |
| `ViewCarry.swift` | `ViewCarry`: one drag of a view by its title from its conversation onto the desktop, from the lift to its one end: its window opens under the pointer as a carrier, drawing the view at rest and taking no input until the body says the view is out to the desktop (`HUDOwnPane`), moved by `HUDDrag`; it holds that window and the showing it was lifted from, and ends once, on its own gesture's end, the button found up (before its window opened too), Escape, its conversation changing, the HUD closing, or its window or the view leaving; let go over the chat, or stopped by any of the others but those two, it goes back; a take-out the body refuses closes the carrier it holds, never a window a view stands in |
| `ViewTakeOut.swift` | `ViewTakeOut`: the user taking a view out of its conversation and putting it back: in the HUD onto the desktop, from its words (dragged by its title, `ViewCarry`); in the window into the Work pane's Pane tab, which only Advanced view draws; each the pane's own Take out or Close lever, its window opened once the body has taken it out |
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
| `AppModel+MadeChange.swift` | `AppModel.change`: the change the user asked for in a made piece from the send on, read from what follows that send (`SentMessage.followedAt`): it stands when its turn is over too, for the new version may land after that (`isDue`, the first one past the newest there was at the send), and ends when the send is refused or its turn fails or is stopped |
| `BoardPainter.swift` | `BoardPalette`: the Mac board's native appearance colours |
| `BoardWordsEditor.swift` | The words of one board card being written in place: Return or leaving it keeps them, Escape lets them go; it can be told to settle from outside (`opens`) before something is done with the board |
| `MadeActs.swift` | `MadeActs`: what can be done with one made version, bound to that version, or to the one its last change by hand earns, which is waited for: save it to the conversation's project folder, by that folder's name, or to a place the user picks; ask about it with the cell or card pointed at; copy it; make it again from all it was made from, or from its words alone when a picture it used is gone; ask for variations; each with its own receipt; a change that was refused is offered to be saved again first; what needs the version's file is off, with the reason, while the file is missing |
| `MadeCompare.swift` | `MadeCompare`: two versions of one piece held over each other at the same place and size, with a divider moved by hand, arrow keys or VoiceOver, the trackpad ticking at the middle: the one before to its left, the one that stands to its right; either that cannot be read says so |
| `MadeFlight.swift` | `MadeFlight`: a small picture pressed outside a made piece's room (the chat's, whichever window or HUD pane it is in) flying to the place the piece takes in that room, over every window and by the wall's own spring, its goal read again each frame so a pane still arriving is met where it is; one waits for the room that opens its piece, and none flies under Reduce Motion or to a piece already standing; `MadePerch`: where a view stands on the screen |
| `MadeHand.swift` | `MadeHand`: what a hand does with a made version where it hangs or stands open: its file under the piece's own name, a film of places as the one video they make, asked of the body each time it is dragged or copied; the one copy, wherever it is pressed, which waits for an edit being saved, puts on the clipboard only what is ready and says in one notice what became of it; a drag that has no file to give says why; the piece taken as what the next words are about, with the cell or card pointed at; and the press that opens it from anywhere, in the window or the HUD, its small picture flying there unless it already stands (`MadeFlight`) |
| `MadeLayout.swift` | `MadeLayout`: where every made piece hangs, worked out from its own shape before any picture is read: even rows that fill the width with nothing cropped, newest first, a day's name over the first piece of that day; and one such row for a strip, as many as fit, with the place left for the rest |
| `MadePictures.swift` | `MadePictures`: how one made version's picture is read for the window's `StandingPicture`: from the open preview or a grant asked of the body for this read, at the size it is drawn: a picture decoded, a video, a sound's wave, a document, a page or a 3D model as `Sight` first sees it, a film of places as its first place with a take, a whiteboard's cards, a table's first rows, a view's rows as they stand; and what the body says of a version, its file changed, unreadable or off the shelf, told to that one picture |
| `MadePiece.swift` | `MadePiece`: one made piece open in its room: its picture flying from its tile, or from the chat, to its place, then the one picture viewer, or the piece's own editor, live view or preview; a table, a board, a film of places or a view keeps its place from version to version; the arrow keys through the wall's order and through its versions; what stands, with its title, its actions and what was asked for, stays until the version asked for is really there, and is let go at once when that one's file cannot be read; a table or board stands once it is read, for that very version; a version whose page did not load says so with the cause and Try again, never counts as there and never takes the place of the one that stands; a piece shows its newest version, a new one taking its place as it lands, until the user picks another, which then stays, and one made again from it is turned to when it lands; a version that is gone, or whose file is, said so with the newest offered; what was said to have changed in it under it; any two versions held over each other with a divider (`MadeCompare`); an area held on a picture or a movie taken as what the next words are about, its edge breathing while that change is made (`AppModel.change`); the version the user asked for turned to as it lands, before its turn is over or after, whatever version they had picked, at the same zoom, with each spot on its own cut, its edge held until then and let go with it, or when the change fails; the version before shown while a picture is pressed and held; a try that was never shown opened the same way and never the newest; the spot something was said of drawn while its words are read (`MadeTold`); what stands now, including the revision of a drawn picture, told to its host (`MadeSeen`) |
| `MadeStage.swift` | `MadeStage` and `MadeRoom`: how a made piece stands in the room it was opened in (the Work pane, a page): it grows out of the tile it was pressed on by one spring, what was there staying behind it unmoved, and goes back into its tile, wherever that hangs by then, by Back, Escape or a press beside it; opened from elsewhere it comes as the small picture pressed there (`MadeFlight`), or arrives with no tile, and still goes home to one when it hangs there; Reduce Motion crosses over instead; the wall over a page is opened the same way |
| `MadeStrip.swift` | `MadeStrip`: a page's one row of the newest made pieces, as many as fit, drawn for a `made` leaf; its last place says how many more there are and opens the wall over that page; a piece pressed grows out of the row into the page's own room (`MadePageRoom`), or opens where Make is shown when the page has none; nothing made draws nothing |
| `MadeTile.swift` | `MadeTile`: one made piece hung on a wall or in a strip: only its picture, the version before standing until the newest is read; the name, kind and length of the version on it, under the pointer, with keyboard focus and to VoiceOver; pressed it opens from its own place on the version it shows, and it is dragged, copied or asked about from there; and that picture by itself (`MadePicture`), which says so when it cannot be read |
| `MadeTold.swift` | `MadeTold`: under one made version, what the user said of it, each line pressed to see the spot it was said of, and the files it was made by, each opened to read; the words are asked of the body when the version is opened, so what was deleted from the conversation is not here |
| `MadeVersions.swift` | `MadeVersions`: a piece's versions as small pictures in one row that scrolls, the oldest first, each wide enough to press and only the near ones there at all, with the tries never shown as smaller marks between them in the order they were made, and a dot on each the user said something of; one is pressed, or the pointer drawn along the row, to turn the open piece to it, the trackpad ticking at each one crossed, and the one open is kept in sight |
| `MadeView.swift` | `MadeView`: a view that is a piece in Make, live where Make opens it: the page the body stands it on, kept on screen while its next version is read, each control saved through that page's own door, its asks and links working as a page's do, and what keeps it from drawing told to whoever opened it; and its small picture, its rows as they stand |
| `MadeWall.swift` | `MadeWall`: every made piece as its own picture at its own shape, newest first, under the day it was made; only the tiles near the screen are there at all, so forty and four hundred scroll alike; at the top a new piece springs in and the rest move over, and further down the tile being looked at stays where it is while they do; and what it last laid out and where that hangs in the room, kept beside it (`MadeReading`) |
| `MakeBoardView.swift` | Mac board host: wheel navigation, and element-scoped Table writes held over the saved table; a Make board's own changes, by drag, menu, key or VoiceOver, go through `MakeEdits`, and the card chosen on it is what "Ask about this" points at, and on both a card's words are laid only over the text the editor opened on, and a table write that fails leaves them on the card (`TableRefusals`) |
| `MakeEdits.swift` | The one edit queue for a Make piece changed by hand, a table, a board and a film alike: edits draw over the saved version from the press and are laid one save at a time; a save carries one id until it is known what became of it, so sending it again finds the version it made or makes it once, and it is asked again by itself when a newer version came meanwhile; a refused save keeps every edit with its reason until it is saved or the user puts the saved piece back; words land only where the piece still says what it said when they were written (`MakePiece.place`), and any others are held beside the piece until their own write is saved; a change whose thing is gone from the newest version is named by itself (`Miss`); and what is about to be done with the piece waits for its open editor and its saves and takes the version they earned, and is not done while any of the user's own changes is outside it (`settled`) |
| `MakeEditsNotice.swift` | What a changed Make piece says above itself: its last save; words that no longer have a certain place, with what stood there when they were written, what stands nearest now and yours, to use, copy or let go; each change whose thing is gone from the newest version, one line each until it is let go; a save that was refused with Save again, and a newer version not read yet with Read again; `MakeNoticeLine`, the shape every such line has |
| `MakeReelView.swift` | A film of places where it stands open: `PageMakeReel` reads one version and its takes, keeps the film that stands until the next is there, and says why one can't be read; `MakeReelView` plays it whole on the stage every film has, its places and sounds in one strip under it (`ReelStrip`), each change by hand going through `MakeEdits` as one version, the film taking the change at once; the place pressed is what "Ask about this" points at |
| `MakeSheetView.swift` | A Make table drawn as a native table that keeps its place while its versions change and shows a table only under the version it was read for; every row and column is there to see, find and change, whatever the size, arrows travel by cell, Return or a VoiceOver press does the same as a click, drawn by the cells in sight (`SheetGrid`); cells, rows and columns change through `MakeEdits` and stay editable while a save runs, an open cell follows its row and settles before anything else changes or is done with the table, and words left without a place stand above the table, never in a cell; a file that ends inside an open quotation mark says so and is not changed by hand; the page says once a version is read, or why it was not; the cell last pressed is what "Ask about this" points at |
| `ReelPlay.swift` | `ReelPlay`: a film of places as it plays in the window: one player for as long as it stands; a change to the film takes the place of what plays at the same moment of the same place, playing on if it was; where it is now and in which place; the picture of each place and the wave of each sound, read again only when that one changed; and why it can't play |
| `ReelStrip.swift` | `ReelStrip`: a film's places in one row, each as wide as it is long, with its picture from the film and its words under it, and its sounds as waves below them where they lie: pressed, a place plays from there; dragged, it takes another's turn; its trailing edge dragged gives its length; its words pressed are written in place; a sound is dragged to where it starts and by its edge to its length; a line stands where the film is and the row follows it; what a take is missing stands under its place |
| `ReelTakes.swift` | `ReelTakes`: a film's file and the files its takes stand at, opened together and held open for as long as anything plays or draws them, told apart by what each file is; and the one video they make, written beside what else leaves by hand and used again while nothing in it changed |
| `SheetFind.swift` | Every cell of a whole table that holds some words, in reading order, looked for off the window's own thread and stopped when the words change |
| `SheetGrid.swift` | `SheetGrid`: a table of any size drawn by the cells in sight, its heading row standing above what scrolls and moving across with it, and brought to one cell when asked; `SheetLayout`, where every row and column stands |
| `SheetSpot.swift` | A cell named by what it is: its table as it stood when the cell was opened, so in a changed table its row is the one whose other cells read the same under their headings, once then and once now, and its column the one whose heading stands once then and once now; only a table that has not changed is trusted by its numbers, and rows or headings that read alike name none |
| `TableBoardTools.swift` | The standing table's named tools, element actions and live card picker |
| `TableRefusals.swift` | `TableRefusals`: the words the user wrote on the table whose write failed, kept for every window that draws it, over the card they were written on, whatever was changed on that card since kept with them, until they are laid, the table is found to hold them or the user lets them go: a move or a colour is never sent with them, a try reads the table's own words first (`next`), and a removal is checked against what the card says there; `TableRefusalsNotice`: each with why it failed, Try again and a way back |
<!-- END GENERATED BLUEPRINT -->

#### Memory

Directory: `Sources/NativeAgentFace/Memory/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Memory/ -->
| File | Owns |
|---|---|
| `EmbeddingModelDownloadRow.swift` | Embedding-model download progress and checked pause and resume |
| `KGMap.swift` | What the knowledge map draws, made off the main actor: each thing once with its size and name, the pairs that touch, who is near whom and which names matter most; its saved spot, or one found beside what it touches while everything already placed holds still (`KGMapPlacing`) |
| `KGMapMotion.swift` | What moves by itself on the knowledge map: the camera gliding to a place (`KGMapGlide`) and the near ones of a dragged thing following it on the house spring, each by how much else holds it, through a change of the graph (`KGMapFollow`) |
| `KGMapNames.swift` | The names on the knowledge map, at one reading size whatever the zoom: which show is chosen once for a step of zoom, the pointed-at and the open always, then the found, then by how much each touches, and none over another (the open one's goes to the other side of its dot when the pointed-at one's is there); only those about to be seen have a layer |
| `KGMapPlace.swift` | `KGMapPlace`: where everything stands on the knowledge map and what the user was looking at, on the map's own measure and never a window's, kept between visits and launches for the data it belongs to, with the open thing the map last went to; a thing not drawn now keeps its spot |
| `KGMapSurface+Pointer.swift` | The user's hands on the knowledge map: the ground dragged moves it, a thing dragged moves with its near ones after it, pinch and scroll zoom where the pointer is, a click opens, a double click centers, the arrows walk from thing to thing with Return to open, and each thing is an accessible button in its place |
| `KGMapSurface.swift` | The knowledge map's one view, on Core Animation layers: a layer for each thing and each line, so a pan or a zoom moves the ground alone and a drag only what moved; what is pointed at, found or open stands in front while the rest recedes by `FaceAttention`'s measure; a change of the graph keeps a drag and where all stands, and only a newly open thing moves the camera; a page capture draws the same map once |
| `KGMapView.swift` | The knowledge map on its page: made off the main actor from everything in the graph, so a filter hides without moving anything, the last map staying until the next is ready; a page capture draws the one made for it before it began; under it the kinds drawn and the way back to all of it |
| `KnowledgeGraphPresentation.swift` | Local graph view and recency choices and the kinds a user can narrow to |
| `KnowledgeGraphRows.swift` | Knowledge map colors for the shared entity-kind vocabulary: one muted family, clear of the teal, green and amber that carry status |
| `KnowledgeGraphView.swift` | Shared graph collection and selected item demands, the entity open kept by the page's session; the map (`KGMapView`) is a page leaf filling the page, holding everything known while the kinds and time chosen only hide, and Find lights what it finds on it where the list leaves out the rest; the graph's list draws in the house look (`facePageKit`, its view filters local plain calls, so they are the house segments, switches and field) while an entity's own detail and the upkeep sheet draw as before |
| `MemoriesFaceNavigation.swift` | Where a link into Memories lands: a memory, a waiting or a let-go proposal opened in place on the page, the graph and upkeep in their sheets, and a search asked from outside put in the page's own field |
| `MemoryReading.swift` | One memory, waiting proposal or let-go proposal opened beside the Memories list: the engine's reading of it, read again when memory changes and when the user acts on it, its correction's draft kept with the item; Forget and its confirmation stand under a memory the reading says is still kept |
| `MemorySearch.swift` | The Memories page's one search field (its words kept with the page, the agent's own search shown in it, Command-F takes the keyboard there), what it found, standing over the list in the list's own rows once the first reading is here, and the page beneath it without its own search rows, made once for each reading of the page (`MemoryPage`): a letter typed draws only the field and what it found |
| `MemoryView.swift` | Memory upkeep acts, full text, feed read status and scoped face observations |
<!-- END GENERATED BLUEPRINT -->

#### Onboarding

Directory: `Sources/NativeAgentFace/Onboarding/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Onboarding/ -->
| File | Owns |
|---|---|
| `OnboardingProfileRepair.swift` | Profile-only repair and completion; preserves persona and skips fresh-install work |
| `OnboardingRecovery.swift` | Recovery uses the durable disposition returned by an act, never the drawing feed |
| `OnboardingSetupPage.swift` | The one setup page: an account in one press, our names filled in, and Start; other accounts, the Chat model and an agent brought from another Mac stand beside them |
| `OnboardingWizard.swift` | First run in one sheet: the one setup page, then saving, recovery or a name repair |
| `OnboardingWizardState.swift` | Local name and progress drafts, the user's name begun from this Mac's account; the Providers face supplies Chat readiness |
<!-- END GENERATED BLUEPRINT -->

#### PageCapture

Directory: `Sources/NativeAgentFace/PageCapture/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/PageCapture/ -->
| File | Owns |
|---|---|
| `PaneLook.swift` | `PaneLook`: the agent's pane (or kept page) drawn for the agent alone, by the shared FaceView with its Send/Keep/Close strip held at its foot as the live pane holds it (on the HUD look the bar carries the title and Close, so the strip draws neither, and a live pane's face and strip take its window's insets and lever look, a kept page's the page window's), laid out whole and drawn at most 2400 points at a time from where the request begins (`from`), saying which points of how many it holds, a HUD window shorter than its face drawn as it stands, in an offscreen borderless window never ordered in, on the HUD page pane's look (its own bar, ink and glass, the glass in the solid ground its look, the pane's own over the HUD's, takes under Reduce Transparency) the plate it wears in its conversation, at the conversation's width, or the Work pane's, at its window's own width and height when it shows in the HUD (its width in the Work pane), at 2x, its view blocks drawn in their frames by the page's own view renderer and their admitted pictures loaded before it draws; never a capture of the screen; and the agent's pane, when it is out of its conversation, shown where it goes (its HUD window, placed and sized as asked, or the Work pane's Pane tab) with the room it answers with, once a new hugging pane's first drawn height has settled; the one presentation of a pane, read from the host the body says it is out to (`PaneRoom.Standing`), what the window shows and the presentation a live host has mounted, with the asking turn (in its conversation, in sight, not in sight, or in a conversation that is not the one open, resting as its line in the HUD's card, in its own HUD window, still drawing, on the Work pane's Pane tab, held there behind another pane, tab, closed Work pane or hidden window, held for another conversation, waiting for Advanced, closed by the user this turn, closed, folded to an orb, covered, or unable to draw), answered to a show, a room and a look alike; and the live pages a pane holds, read for pane.read |
| `QuietCaptureSession.swift` | Read-only capture assets, a conversation's page pressed from the rows this window holds once they are what the body last said, the small pictures of the made pieces a wall or a page's strip shows first, the knowledge map laid out before it is drawn, native preview completion receipts and scoped resource settlement |
| `QuietSelfAdminRender.swift` | Offscreen bitmap drawing, local page routing and composer presentation |
<!-- END GENERATED BLUEPRINT -->

#### Pages

Directory: `Sources/NativeAgentFace/Pages/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Pages/ -->
| File | Owns |
|---|---|
| `AdvancedPageComponents.swift` | checked display words for item status |
| `AgentScreenView.swift` | Home, a page like any other over a read-only door, and room slots with live navigation; the rooms column in the rail's words and bar, one focus stop whose up and down arrows choose the room and scroll it into view |
| `FacePageView.swift` | Page slots, answering doors and document demands, a leaf or view block handed to what draws it, a `made` leaf to the strip of what the agent made, its pieces and wall opening over the page (`MadePageRoom`); a page `FaceFence.keepsMain` does not keep (not Trust, the Inbox, a single item's sheet or the approvals list) drawn in the house look (`facePageKit`), its summary on its sections' heading edge and its scrolling rows dissolving under it, a fenced page as before; one body for a page's whole life (its heading above one `FaceSelectionView`, or the top of what scrolls in it where the page is given little space, `pageHeadScrolls`), waiting, reading, failed or drawn, what it last held (`HeldPicture`) drawn as that same face until its first reading, which then arrives as a difference in it, a link pressed before that answered as it arrives if a row still offers it, an item opened beside or over its list (`FaceBeside`), and a link that will not open said on the row touched; Memories' own search (`MemorySearch`) under its heading, what it found over the list and a memory opened in place (`MemoryReading`); the Desk's open item, the sections its face leads with up to its tools, drawn there with its own session, shown waiting the moment a row is clicked until that item is published or could not be, and gone the moment it is closed, the engine told one act after another; `FaceObservation` holds its body reader only while its page is shown or reached for (`facePageStage`), one reader told when the page comes into sight or folds away, and its view's own search slot only until that search is replaced or the view closes, and a page's waiting spinner is still while it is hidden; MacFaceLinks owns destinations, a Desk item's Reply being none of them: it is taken in hand where it was pressed (`AppModel+DeskReply`); what is pointed at on a page is held by the ask bar of the window it is in, else by the conversation |
| `FaceSourcePages.swift` | `FaceSourcePages`: the window's one owner of what runs in a view (`FaceSourceThing`: its live page, movie or Make mockup), held by its place in the pane and its source for as long as the pane's face draws that source: a host (`FaceSourceStand`) says whether it is in sight, the newest one in sight has the thing itself (chat, desktop, Work: handed over, never a second), and with none it is taken out of the window and paused, whole, until one is; at most `restedLimit` rest, the longest out of sight ended first and one the user typed in or is playing last; ended when the face draws that source no more or the pane goes, though a host still on its way out keeps the picture it has; and what each says for the agent's pane.read: the failure of any, and of each live page what it shows now (from one snapshot of its address, title and the text in its viewport) or that it is not seen |
| `FaceSourceView+Movie.swift` | A view's movie (`FaceSourcePlay`, held by `FaceSourcePages`): one player for its admitted file (through its grant) or address (no cookies), muted unless the user turns its sound up, looping on loop, its controls quiet until the pointer is over it (none on controls:false), playing by itself only while muted, its window shows it and Reduce Motion is off, paused whenever it is not seen (its window covered, the block scrolled away, or no host has it) and playing on from there when it shows again if it was, and a play it started itself paused when Reduce Motion turns on; its poster over it until it first plays; a movie with no length, a load that fails or an item that fails while playing said in place; its looper stopped before its queue is emptied |
| `FaceSourceView+Web.swift` | A view's live page (`FaceSourcePage`, held by `FaceSourcePages`): one web view per view block the user scrolls and clicks, JavaScript on, suspended by WebKit while it is out of the window, its own non-persistent store (no cookies of the user's or the app's, not the built-in browser's session), only http(s) followed (new windows, downloads, file: and every other scheme refused, no camera, microphone, file picker or dialogs), media only on the user's gesture and suspended (once, and released once) while it is not seen; a first load that answers with a picture or a movie shown as one, a first load the page refuses or that fails said in place, a superseded navigation's answer ignored, and one that stops running while out of sight opened again when it is back |
| `FaceSourceView.swift` | `FaceSourceView`: a view block drawn in the face's content layer at its section's width, its frame from aspect or height before any pixel arrives, continuous corners (by default the pane's own less its inset, never under the inline radius) and no border (a hairline under Increase Contrast), what its source was admitted as (a picture fading in, a movie, a live page, a document through Quick Look, a Make piece) or a quiet named state saying what and why (a failure to load noted for the agent's pane.read), its caption beneath, one VoiceOver label; a movie, page or Make mockup of a live pane stands here but belongs to `FaceSourcePages`, told where it is (`FaceSourceSpot`) and whether it is in sight (its page or chat shown and the block scrolled into view) and seen (its window uncovered too), any other source owned by its own view, and an offscreen drawing shows an admitted picture and names the rest |
| `FileDrag.swift` | `FileDrag`: a drag that asks for its file when it starts and leaves the hand with a real one once it is there and the button is still down, so the Finder and the chat both take it; and `FileGrip`, what is pressed and dragged that way over a picture drawn by SwiftUI |
| `MacOpening.swift` | The window's one way to hand a file or a link to macOS: an open macOS declines is an error the caller says; a file that is gone is said so, and one that would run is shown in Finder instead |
| `MacWorkOverviewDetail.swift` | Shared work facts and document body; an approval or an Inbox matter is its own Inbox row with its answers |
| `MovieStage.swift` | `MovieStage`: the one place a movie is watched or a sound is heard whole (Look, a made piece, a film of places by the player that plays it), a sound as its wave with a line where it stands: the system's own controls, dragged out as its file, and an area of the moment it stands at held by a press above the controls and a drag, which stops it there; the same cut reopened with that area stands at that moment with the area drawn, which goes as soon as it plays on |
| `PageSheetHost.swift` | Shared page sheet framing and the focused Desk research sheet |
| `PageSheetStage.swift` | How a page opens a destination: `pageSheet(isPresented:)` and `pageSheet(item:)` present the system sheet, except under a `PageSheetStage` (`stagesSheets`, each HUD pane's own), where the destination takes the pane in place on the pane's own glass: its `ShellSheetHeader`'s title and Done become the stage's bar (`sheetBarInPlace`; a destination with no header gets the bar with Done alone), above it the rest of the pane given to the destination as the pane gives a page, its own size and never inside a scroll (`shellSheetFrame` filling it with no minimum, `PageSheetFrame`), so a list, scroll or editor in it is its one scroll at the pane's full height, and a destination with none scrolls itself there (`scrollsInPlace`), a destination it opens staged over it in turn, the swap crossfading; a presentation offers itself to the nearest stage host's own room (`PageSheetRoom`), its view refreshed each time its presenter draws and withdrawn as it ends, the newest offered on top, so a host learns of its destinations without reading the page beneath; the content beneath stays mounted, hidden, disabled, out of accessibility and out of chat's commands (its own `chatStage`, not shown), given back as it was; a page that was left (`FaceStage.left`) presents nothing, and one shown when its page is left closes with the leave, its binding cleared, while a pane only folded keeps its destination mounted, a system sheet stepping out of sight and back with it; each presentation is its own `SheetInPlace`, closed through its one `close` however it ends (its Done, `SheetDismiss`, Escape sent by the HUD to the pane's most recently drawn one, `top`, a pane closing, `closeAll`, its presenter going), which clears its own binding only while it is still the one shown and runs `onDismiss` once; a replacement ends it the way the system sheet does (a new item ends the old one with its `onDismiss`, a Boolean sheet whose content changes ends nothing); that room's size, read where a sheet draws and never by the page, caps the width and height of a system sheet at the size of the main window or stage that opened it, its minimum and ideal both yielding to that room; `sheetFaceStyle` keeps the pane's face style where a sheet draws the Mac's |
| `PictureStage.swift` | `PictureStage`: the one viewer for a picture, wherever a picture is looked at (Look, a made piece): fitted whole, zoomed by pinch or a double-click where it was pressed, moved by two fingers or a drag, dragged out as its file while it is whole, an area of it held by a press and a drag (`SpotHold`), where it opens, until a click lets it go, the picture before it shown while a press is held still, a press beside it answered; another picture of the same thing put in it crosses over the one that stands at the same zoom and the same spot, and another thing's starts whole; and the place in a row with its steps (`PictureSteps`) |
| `ResearchView.swift` | Shared research form and result rows over the existing search owner |
| `RunDetailSheet.swift` | Saved run detail uses the shared document demand and TextKit renderer |
| `ShellPageContent.swift` | Page drawing for shell destinations |
| `SpotHold.swift` | `SpotHold`: a press held still over a picture or a movie, which shows the one before it for as long as it is held (`peeks`), or, dragged, draws the area it takes and hands it on as parts of the whole when it is let go, with a movie's moment, or a sound's where the area begins on its wave; the area that is held stays drawn, at one width however far the picture is zoomed, and breathes while the change asked for there is being made, still under Reduce Motion (`SpotHolding`, what the place that shows the picture knows of it); until the user has held an area once, a faint corner frame follows the pointer over it |
| `StandingPicture.swift` | One file across tiles, strips, the open piece, comparison and Look. Viewers and captures share a read per revision, size and appearance until the last leaves. A new announcement retires every size together. The old drawing may stand until the first new size lands, but only the announced revision is ready. A failure clears the picture everywhere. |
| `ThingOpening.swift` | Every thing the window shows opens: click and one that is a version of a piece in Make, as the body finds it by what was said of it, its verified place in Make (`findMade`), opens as that piece at that version wherever it is pressed, its small picture flying there (`MadeHand.show`); any other is looked at (the Look tab in Advanced, the Work pane in the HUD, in place of the conversation in Simple, with Close), bound to the conversation whose transcript drew it, as that renderer says, and opened in its own app instead when no window shows that conversation's look (a detached conversation that is not the open one), double-click to its own app, right-click ("Ask about this" first, in a conversation with the agent), drag out under its own name, a copy made for that name put in place whole, however many ask at once; the look (`WorkPaneLookView`) shows a picture on the one picture stage, a movie on its own (`MovieStage`), an area of either taken as what the next words are about, and any other file in Quick Look, and steps through the pictures it was opened among, by arrow key or button, the one before standing, with its own title and actions, only until the next is ready or cannot be read |
| `TodayView.swift` | Today's posted face and Activity destinations; opening the page starts no source reads |
<!-- END GENERATED BLUEPRINT -->

#### Personality

Directory: `Sources/NativeAgentFace/Personality/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Personality/ -->
| File | Owns |
|---|---|
| `DocumentAlignment.swift` | One side of a document against the passages it began from, in order: what each of those passages is now (the same, changed, or nil once taken out) and the passages added before each; between passages that did not change, those that share the most words are the same passage |
| `DocumentMerge.swift` | A document the user edited while its saved version changed, read passage by passage against what they began from (`DocumentAlignment`): a passage one side changed, added or took out stands as that side has it with nothing asked, and one both changed is a choice; a choice belongs to the passage it is about, so it is kept when the saved side moves again and asks to be looked at once more |
| `DocumentMergeView.swift` | A document changed on both sides: each passage both changed with what each side did to its words, whose and when, and the user's choice of one, the other or their own words, kept as a draft and asked about again when the saved side has moved since; what only one side changed stands, both whole versions and the one that would be saved a press away, and nothing saved until every choice is made |
| `DocumentMergeWords.swift` | One side's words for a passage of a document changed on both sides, with the words that came lit and the words that went struck through |
| `DreamsView.swift` | Shared diary selection kept by the page's session, owner-held entry demands and the diary's checked cycle levers |
| `PersonalityEditor.swift` | Shared starter and identity forms, field settlement, and a document whose saved version moved under the user's draft (`DocumentMergeView`), whose save leaves what was typed after it as the draft; memory owns USER |
| `PersonalityFaceDestinations.swift` | Personality face links open its existing identity editor and Dreams |
<!-- END GENERATED BLUEPRINT -->

#### Settings

Directory: `Sources/NativeAgentFace/Settings/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Settings/ -->
| File | Owns |
|---|---|
| `FacePreference.swift` | One preference read or set by a view, and what its switch says when it cannot be read or saved |
| `SettingsDock.swift` | Draws the body's permission guide for as long as its call is open: under the System Settings window when it fits, else beside it, one step, and the grant-holding app as one tile to drag; never the key window, so the Window menu holds the same acts |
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
| `AwayLine.swift` | An unsaved window or draft with Save again, and the line while no body is there (`WindowAway.line`), with the button once it is not opened again by itself: a pill where the notices are (`AwayLine`), and in the HUD a line of the card (`HUDAwayLine`) |
| `BehindHUD.swift` | `BehindHUD`: what the main window holds while the HUD is the app: the open conversation restored, and the session list and layout observed; no sidebar, page, transcript or composer is built until the window is back |
| `CommandPalette.swift` | The window and HUD palette, opening a result on Return, with explicit actions on active Desk rows, the shared note editor and a version checked close |
| `CommandPaletteInventory.swift` | Saved things a palette row can open |
| `CommandPaletteModel.swift` | An open palette's one set of candidates, their words made ready off main as they arrive and narrowed in the same keystroke, in the HUD after the pane acts the words name, its selection, the passages the body finds for exactly those words, and a Return held for them until their first result |
| `ContentView.swift` | `ContentView`: the place the user is at, taken from the window it takes over from (`KeptPlace`), the view it is shown in, first run and window navigation |
| `FaceWindowAction.swift` | Window commands retain ordered, checked requests through their mounted scene |
| `MainWindowContent.swift` | Renderer main-window content and opening |
| `SettingsNavigation.swift` | SettingsLink routes to canonical pages; ShellPageFrame supplies shared page layout |
| `ShellAskBar.swift` | `ShellAskBar`: one line of glass at the foot of each page but Chat. The page and each opened thing (`AskBarOpening`) have their own address (`AskBarAddress`) for words, files, hand and follow-up. The page can resume an item's draft by title even when the item is gone. A question keeps its own words until answered, Escape gives the bar's back. `ShellAskedLine` leads to the saved answer or the question and shows progress, refusal, failure, stop or uncertainty, also under a row that asked |
| `ShellAskBarPlace.swift` | `ShellAskBarPlace`: where a page's ask bar stands, so a press in its window finds the bar's own hand and can put the caret in it (`Bar`); a bar that is only kept laid out has none |
| `ShellFaceCalls.swift` | Scene, Desk, Work pane (in the HUD, Make and Sense on its own glass; refused where nothing would show it; a made piece answered once the open piece says what stands there) and clipboard reverse presentations |
| `ShellFocusKeeper.swift` | `ShellFocusKeeper`: keyboard focus never rests on a stage that is not shown; it reads the stages of whatever holds focus (`faceStages`) and puts focus down the moment one of them is hidden |
| `ShellHeld.swift` | `ShellHeld`: what a window keeps mounted and covered (the chat, a page it has shown) held at the size it last showed at, so sizing the window lays out only what is seen; it takes the room it is given again as it is shown |
| `ShellPlacePage.swift` | `ShellPlacePage`, the one host every shell draws a place's page in (Advanced, Simple, each HUD pane): its notice, its tabs (a HUD pane's bar draws them there instead), its ask bar standing over the page's foot, the page dissolving as it reaches it and passing beneath (`ShellPageSpace`, which also says from the space the page is given, under 700 by 560 points, that what a page says about itself scrolls with it, `pageHeadScrolls`), and the last four pages it has shown, most recent first, kept mounted in its room so coming back to one is a change of opacity; only the shown one is visible, hit-testable and exposed to accessibility, each holding the one stage that says whether it is shown (`facePageStage`, set once, so a switch changes no environment value and no enabled state over a page) and a hidden one hidden as Chat is, the focus it held let go when it is left; Chat shows none and keeps them, and the last place's tabs and ask bar stay laid out and hidden under it, so the room keeps its size and a kept page is not measured again by coming back; a hidden page is held at the size it last showed at (`ShellHeld`), so sizing the window lays out the shown page alone; the page the pointer reaches for (`ShellReach`) is mounted hidden beside them with its stage `reached`, so it reads while the pointer stays and the click is a change of opacity even on a first visit, and it joins the four only when shown; the pages laid ahead (`ShellReach.laid`) stay mounted the same way, their stage left, until memory is asked for back; an offscreen drawing draws only the shown page |
| `ShellRailPages.swift` | Checked layout display, tab matching and saved selection, Diagnostics page |
| `ShellReach+Ahead.swift` | Each page the window's places can open, laid once out of sight while nothing runs and the main run loop rests, one after another, each read once without a subscription before the next, so its first opening is a change of opacity; then the small chat, if it is on. Memory pressure ends the laying and gives the laid pages back |
| `ShellReach.swift` | `ShellReach`, where the pointer is reaching and where each place opens: a rail row or page tab under the pointer names the page it would open, the place host mounts that page out of sight and lets it read ahead while that control holds the pointer (the control that reached lets go on leaving or disappearing), so the click only shows it; a reached page that comes to be shown is no longer reached; and the pages laid ahead of any reach (`laid`) |
| `ShellRoom.swift` | A region that takes the room it is given: a size offered from above is answered here without measuring what is inside; only a question with no size offered asks the content, and it has no alignment of its own, so none is found by measuring what is inside |
| `ShellSidebarRail.swift` | The rail, a plate floating one step in from the window on every side; place rows shared with Simple and the HUD (in the word inks the HUD turns to its own), the Desk row's waiting mark, the selection bar that travels on a spring, and the focus ring, with the label on the place words’ edge (`shellRowLabel`) |
| `ShellSurface.swift` | Mac place layout and last tab; the pages a place shows as tabs, none when it has one page (`tabs`), and `ShellSurfaceTabs`, those tabs, named by their place to accessibility, over the page in a window and as the bar of a HUD pane |
| `ShellTabs.swift` | Shell page/tab components: `ShellTabs`, words with a "here" bar under the chosen one that travels on a spring, one keyboard stop whose arrows move the choice, a tab group to VoiceOver, scrolling sideways (keeping the choice in view) when the words outgrow their column; tabbed page layout (a tab once opened stays mounted and reads only while it is in front) and the dissolve a page's scrolling content fades by at its top (its foot fades into the ask bar, `ShellPageSpace`; the gap held as the scroll content's own margin so a list and a stack both keep it; a hard edge under Reduce Transparency) |
| `ShellWindow.swift` | `ShellWindow`: Simple and Advanced as one window, differing only in the side column; the one chat, the agent's or helper's thread chosen beside it or by its link (`ShellPane`, `page:home/agent/<id>`), a thing looked at in Simple and the place's page keep their identity when the view changes, and a covered chat is held at the size it last showed at (`ShellHeld`) |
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
| `AgentOverlayReport.swift` | `AgentOverlayReport`: the pointer and mark share one click-through panel design and report visible windows as one set, so the body excludes them from captures and obstruction |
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
| `AgentPresence.swift` | Agent presence card: the agent's name, its living mark and what it is doing, in words of the agent's one activity reading, turning still when it does, or, when no turn runs, what is still out and when it is next due, a press on it going to the words it was said in, and "Here" only when nothing is; while the user's words name one thing the app holds, that thing as it stands, a made piece with its picture; where the live sidebar asks for it, the quiet card's line is the newest matter waiting on the user, a sibling control that opens it, or the card of what they don't know yet when more is there, and with nothing waiting the newest news on Today or the HUD's morning offer, opening that card (in the HUD too, where the card is two controls: its mark opens the chat and the rest of it is Places, saying so to accessibility with whether they are open); the card's tap wears `.shellPlain`'s hover and press in the card's own shape |
| `ContactPortraits.swift` | Finished portrait bytes decoded off main, the initial tint until then; Clawd and helper tile drawing |
| `SimpleContactThread.swift` | A contact's thread as one transcript, headed by its name in a window and by its one line in a HUD pane's bar (`SimpleContactLine`), its separate conversations in one menu so the words keep the room, pending rows and their commands |
| `SimpleHelperThread.swift` | One thread from each helper's index row, with the page's controls and brief under the name, dated runs opening their own entries, messages and an explicit recipient |
| `SimpleMessageStanding.swift` | The quiet word under a message of ours in a helper's thread for what became of it, saying more when pressed |
| `SimpleSidebar.swift` | The agent's card, the places, and the folded Agents and Helpers lists in the layout's order, all on the place words' one left edge, the fold lines (and in the HUD their rows) on the shared row button (`.shellRow`); `SimplePlaces` is shared with the HUD presence dropdown, which peeks a place's page on hover and unfolds and folds Agents and Helpers on the glide (`HUDPlacesFold`) |
| `SimpleThreadComposer.swift` | `SimpleComposer`: the shared field, Stop, Send and foot for a contact's or a helper's thread, one draft per recipient; a thread written to a contact takes no files, since its route carries words only |
| `SimpleThreadLines.swift` | A helper's thread line by line, each message of ours with what became of it, the user's own messages on their way or refused standing where the thread stood when they went, until the thread has their line |
| `SimpleThreadPlace.swift` | `SimpleThreadPlace`: where the user is in one agent's or helper's thread and the document open over it, kept with the window while the thread itself is not drawn |
| `SimpleThreadPresentation.swift` | Thread typography, line formatting and local geometry |
<!-- END GENERATED BLUEPRINT -->

#### Transcript

Directory: `Sources/NativeAgentFace/Transcript/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Transcript/ -->
| File | Owns |
|---|---|
| `ChatMarkdownTable.swift` | `ChatMarkdownTableView`: a transcript table: a header with a clear order sorts, reverses, then gives back the written order; Copy hands other apps the rows as shown, or one row from its own menu; a row is asked about from its own cells and dragged out as its cells by the ground beside their words, which are selected as ever, and says where it is drawn when it is gone to, whatever the order; where its rows make a chart (`TableChart`), one press beside Copy, in its menu or for VoiceOver shows them as that and back, in the same card and order, and a row the chart leaves out is gone to in the table; how it was left is its `TableLook`, which Find leaves alone: while the match it stands at is in here, this reader sees the table; a press on its cells' words is seen (`TranscriptHostedWords`), one on a header is not; a table too wide for the column scrolls inside itself |
| `HeldPrint.swift` | `HeldPrint`: one page's print of what is held of a conversation: its rows given to the press as they change, words added to the row being written on their own, its layout and its end told in order, and what is next after the version the page shows; Shotgun is given the last ten said and what waits on the user |
| `MessageAttachments.swift` | Granted transcript resources: pictures, and the first picture of a movie, a document, a page or a 3D object, alive over it while it is seen (`MessageAliveView`), drawn from their own file at the size they are shown, their place held at that size until then, file chips, off-main bookmark resolution, and pictures (bytes or a granted file, a drawing at the size asked) decoded off main once and held |
| `MessageBubbleActions.swift` | Bubble hover controls, "Ask about this" among them, and canonical message JSON sheet |
| `TranscriptAttachmentViews.swift` | Resolved conversation attachments, a movie, a document, a page or a 3D object as itself, a shown view in its place, the rows of the settings a turn changed, the row of the open thing some words stand for, Inbox acts and contact-thread feed presentation |
| `TranscriptAttachments.swift` | The Mac's hosted attachment views on the Shared hosts: the things of the rows held, a step's things and the row some words stand for read from the body when they are first on screen and again when they are opened or changed, the settings a turn changed, box with its voice note's playback and whether it is in sight, host and model, a sent message's chips until the conversation carries them, the look a table was left in (`TableLook`), and the way a thing drawn by one is asked about (`AskAbout`), on the face that holds it when it is a mark |
| `TranscriptClipView.swift` | `TranscriptClipView`: the transcript's clip, where a conversation shorter than its window rests at its own top while the find line has room above it, and can be scrolled down out from under the line |
| `TranscriptDayMark.swift` | `TranscriptDayMark`: the day the reader is at, in words beside the scroller's thumb while the hand holds it, with the trackpad's tick as the hand crosses into another day; nothing where no day is known |
| `TranscriptDocumentController+Find.swift` | Finding in the transcript: the ask to the body, where a found place stands in the drawn text or inside a hosted view, going there and back, marking what is in sight, and the room at the document's top the find line stands in, made and taken back without moving the line being read |
| `TranscriptDocumentController+FromAbove.swift` | What seeing the talk from above needs of the page: the pinch on it, which row is under a place on it, its sittings asked of the body, and a sitting opened with its first words standing where they were pressed, no lower than a third of the way down |
| `TranscriptDocumentController+Hand.swift` | What the user holds, in this document: words selected by the user's own press or key taken as the blocks and places they start and end at, as much of them as Copy gives, drawn selected again wherever those stand after a relaying, new rows or a return from out of the kept stretch, in every window that shows the conversation, and let go with the selection, on an empty press, on a press on words a hosted view draws (`TranscriptHostedWords`), or when an accepted script takes their message or the words themselves away, never because a row is only not loaded; what accessibility or the agent selects is only selected; a message, step or code block named for "Ask about this", an item of a list there its own words without their mark, drawn selected so they can be dragged out like any,, which puts the caret in this window's composer; and going to the place of what is held or was sent with a message, a Desk item to the Desk, words said in another conversation to that conversation, a made piece opened where Make is shown, and for a thing from outside only a word of where it was; and the newest words the user sent here (`lastSaid`), one still going or not sent and one from their phone, Telegram or Slack included, never what was sent for them |
| `TranscriptDocumentController+Held.swift` | A reader of what the window holds: opened over the held rows, far enough back to stand on the user's place at once, told as they change, with their things and what went wrong with reading them, and let go; more rows where some are missing near the reader, and the rows round a message sought, asked for through them, and a message said to be gone only on the body's word; the place an earlier window left is taken up as this one takes over |
| `TranscriptDocumentController+Interactions.swift` | Reading line and offset across conversation switches, hit testing, hover, reveal and message actions |
| `TranscriptDocumentController+OpenWords.swift` | Words that stand for something open, in the window: the one under the pointer with the line that says how it stands, a web link, in a message still going too, with where it goes when its words do not say it, the thing's own row opened and closed beneath them and read again when it changed, the place of what a turn changed, and a change taken back by the user |
| `TranscriptDocumentController+Scroller.swift` | The scroller over the whole conversation: shows where the reader is in all of it, and takes them to the place its thumb is put on, once the rows round that place are here when they were not, and says the day that place is in |
| `TranscriptDocumentController+Sent.swift` | The user's sent messages drawn at Enter in the body's own look, each where the conversation stood then, until its own row is there; one that did not go keeps why, Send again, Edit and Remove under it |
| `TranscriptDocumentController+Sight.swift` | Visible replies and final blocks in a resting window. VoiceOver separates painting from entering a reply as the turn settles. |
| `TranscriptDocumentController+Text.swift` | What the transcript's text view asks its document: where a pressed link goes (its own ones to a held place, a fold, the row some words stand for, a changed thing or its taking back, the rest to the Mac), and which words writing tools leave alone |
| `TranscriptDocumentController+TurnLine.swift` | The turn line's place in the document: hosted below the last paragraph for the whole running turn, its height part of the document's end, its running row riding the visible bottom edge while the user reads above it or the document does not hold the end, clear of hover controls, ticking only while its window is on screen or yielding to the agent's pointer |
| `TranscriptDocumentController.swift` | Mac transcript geometry, layout as one owner spending one slice a display frame, or while its window is not drawn (`isDrawn`) laid at once with the rest a slice a turn of the main actor, so it is never behind, painting, when its opening page stands (painted, or known not to be drawn), when its conversation comes on the screen and leaves it, how long its first paint took, a reader that stands while its window is on screen, or for as long as the HUD's chat does, and each conversation's reading place |
| `TranscriptDocumentView.swift` | `TranscriptDocumentView`: any run of a conversation as one document, telling the things it shows which conversation they belong to; hover bar, host handle, why the conversation could not be read over what is held of it, with Try again, the talk from above over it, what Escape lets go of once find is closed, and the notices, sheets and speech that end with the conversation they began in |
| `TranscriptFind.swift` | `TranscriptFind`: what one chat window is looking for, one search at a time as one value (the words, the body's newest answer for them, the place it is at, the jump it still owes, what stopped it): new words replace all of it and end what the old ones had coming; the first jump goes to the newest place when the answer comes and is given up when the user moves by themselves; a conversation that changes underneath only changes the count, asked for again a few times a second at most; a place counts as visited once the transcript stands there, and closing, by Escape too (`FaceEscapes`), leaves the user at the last one visited or takes them back when there was none |
| `TranscriptFindMarks.swift` | `TranscriptFindMarks`: the found words' marks laid over the transcript's text in its own ink: soft for each match in sight, firm and rimmed for the current one, which pops as it is reached or fades in under Reduce Motion; never hit, never spoken |
| `TranscriptFindStrip.swift` | `TranscriptFindStrip`, `transcriptFind`: the find line any chat lays over its own top, in the house's glass: the words, the count, older, newer and close, by key, by pointer and to VoiceOver; the document has its height as room at the top while it stands (`makeFindRoom`), and nothing being read moves |
| `TranscriptFragments.swift` | The Mac's user bubble (with its provenance line above and what became of it below) and code fragments; the shared delegate picks them |
| `TranscriptFromAbove.swift` | `TranscriptFromAbove`: one chat window's conversation seen from above, in its sittings: how far off it is seen, as the fingers have it or on its way up or down, the sitting being read and the height it is held at, the sittings asked of the body as it rises and kept for the next time, the sitting being opened, up until its words stand, and the way back to the line that was read, by Escape too; whatever takes the reader to a place brings the talk near again |
| `TranscriptHostedScroll.swift` | An up-and-down scroll over a hosted view that only scrolls sideways (a wide table, a picture row) goes to the chat, decided once where the gesture starts and held through its glide |
| `TranscriptHostedWords.swift` | A person's own press on words a hosted view of the transcript draws (`TranscriptHostedPress`), known by the text view under it or by the ground laid behind selectable words (`TranscriptHostedWords`), and never one on a control among them, tells the document, which lets go of the words held before |
| `TranscriptScroller.swift` | The transcript's vertical scroller: stands for the whole conversation, and gives the thumb's place to the reader while the hand has it, the day it is at said beside it (`TranscriptDayMark`); the HUD draws it as its knob in a subclass (`HUDTranscriptScroller`) |
| `TranscriptSettingRows.swift` | The settings a turn changed, each as its own row in the chat: the row its page draws, found there by the setting it sets and pressed through that page's door, live while in sight, with what it was before in place of its detail and its words leading to it on its page; until that page is read, the page as it last stood or the change's own words at the same height; one its page does not draw reads as the change's line, with its Take back |
| `TranscriptSittings.swift` | The talk from above as it is drawn: the page draws back and lets its sittings through round the place under the fingers, each a button with its time as the page says it, its first words and the small pictures made in it; pinched or pressed it opens, the arrow keys go from one to the next when it was asked for by key, VoiceOver reads each as one, and with Reduce Motion the two only cross-fade |
| `TranscriptSizeCommands.swift` | The size of a conversation's words in the View menu: Bigger and Smaller while there is room in the range, and Actual size |
| `TranscriptSpeakers.swift` | Who said each message of the transcript, for VoiceOver: the name said as reading reaches the message's first words, each message a heading that begins with it, the first laid line or readable attachment of an answer opened by its message id, and the rotors that go from message to message, through the user's own, and through what waits on them. A step, a quiet line and a time are no message |
| `TranscriptStyle.swift` | Layout tokens, the transcript's text zoom and its one scale and font, and `transcriptFont`, the same font for composers and transcript-hosted views; `TranscriptInk`, its AppKit inks, its cards' fill and rim `QuietCard`'s |
| `TranscriptTableLayout.swift` | Rows and columns of a transcript table: every column as wide as its cells ask up to a comfortable width, spare width shared out, a rule under each row; the row order never changes a width |
| `TranscriptTextView.swift` | The one NSTextView (TextKit 2) and its scroll view: menu, pasteboard, keys (what types goes to the composer of its window, first key included, and the composer finds it back: `standing`), selecting as taking when a person's own press or key does it, settled at that press (`userSelects`), hover, folds, VoiceOver's rotors and the speaker's name at a message's first words (`TranscriptSpeakers`), the soft edges, and a column centred in the whole room, the scroll bar's lane included, so it stands over the composer and never shifts as the bar comes or goes |
| `TranscriptThingRow.swift` | Pictures in a message open among their neighbors. The smaller pictures and files of a step stay in a single scrolling strip |
| `TranscriptTurnLine+Row.swift` | The turn line's one row at the transcript's type: the agent's living mark, words that slide in place and say "No movement" once the turn stalls, when the elapsed time leaves, the trail of finished steps, the running step's glimpse, and the opener; words keep their room as the row narrows |
| `TranscriptTurnLine+Steps.swift` | Under the turn line: the steps taken this turn opened in place with the turn's own Withdraw unstarted steps lever, and that request kept readable with its Check after the turn ends until it settles or is dismissed |
| `TranscriptTurnLine.swift` | `TranscriptTurnLine`: for the whole running turn the conversation ends in one line of what the agent is doing (mark, words, elapsed, trail, glimpse, the steps it opens, sign-in while waiting for an account); the model answering is in its help; a withdrawal still unsettled when the turn ends stays readable with its Check |
| `TranscriptViewPlace.swift` | A shown view in its place in the conversation: live through the pane's one session, door and slot while that showing is held and in sight (out of sight it stands at the same height with its session, its page, movie or mockup taken out of the window whole (`FaceSourcePages`) and nothing of it moving; no demand then, nor while another host draws it, so no interval reads), at the column's width and its natural height up to a ceiling and then scrolling inside; Send under it when it has controls, "Ask about this" in its menu, and Keep, Take out and Close as quiet words on hover or keyboard focus, always there to accessibility and in its menu; dragged out by its title onto the desktop in the HUD (`ViewCarry`); one quiet line that says where it is and brings it back while it is taken out or rests in the card; and its still with its time, links and chart readings working, once the showing has ended (not while the user is dragging something in it: it stands live until they let go, a newer showing taking what they set); one that could not come back says why under its still, with Open again and Let go; a still come into sight is asked for once (`sightView`), which wakes a waiting showing or opens its pictures |
| `ViewPlate.swift` | `ViewPlate`: the one surface a view wears in the conversation, on screen and drawn for the agent alone: its title with the words beside it, its line, its face at its natural height up to `ceiling` (less in a small chat) and scrolling inside past it, and to the row that holds the found place, and its foot; and `ViewLevers`, a pane's published levers told apart: Send, and the quiet words |
<!-- END GENERATED BLUEPRINT -->

#### Waiting

Directory: `Sources/NativeAgentFace/Waiting/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Waiting/ -->
| `WaitingCapsule.swift` | The chat header's one sign of what the user doesn't know yet: how many things wait on them, or that it could not be read, else what is new in Today's words, pressing to the thing itself or the card, which opens here from the menu bar and the Dock with nothing new too |
| `WaitingPopover.swift` | What the user doesn't know yet where it was pressed, the same card in the window, the HUD and from the menu bar: Today's line, what waits on them with its answers, what they asked for that is done and what is new, taken from Today's own drawing; a waiting row opens its matter here whole with its answers and a way back, while an answer's link goes where it leads; what stood in full view while it was open is told as seen when it closes, and nothing new is Today's one line; drawn on the Inbox's own session so an answer on its way or refused reads the same in both |
| `WaitingPress.swift` | `WaitingPress`: a press on what the user doesn't know yet. One matter with nothing else new opens itself, and otherwise the card opens; a matter whose card stands in a conversation goes to that card, one with answers opens where it was pressed, a note with no conversation is read there, and any other goes to its own page; a press made outside the window, in the menu bar, the Dock or Shortcuts, lands the same way (`land`, `waitingLands`) on the chat's capsule, or on the HUD's card |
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
| `BesidePage.swift` | The page the agent works on, drawn beside the talk by the Work pane: a Desk item or a memory as its own reading, taken without opening it on the user's page and read again when that page changes; any other place as its page, brought to the item where the page draws it; Open goes to the place itself |
| `WorkPane.swift` | The Work pane beside the talk: its tabs and native Make/Sense hosts, shared Steps, Screen facts and read documents, the page the agent works on under that page's own name, the Pane tab while a pane of the conversation is out to the Work pane, showing the one the user last took out, the others reached from its title, and one closed let go; its width moved by its divider or VoiceOver; any press in it said to its state as the user's hand; the button that opens it, and the piece or live preview that does |
| `WorkPaneMakeView.swift` | The Make page wherever it is shown (`WorkPaneMakeView`): the wall of what the agent made, one piece open over it in the same room; a piece's granted preview by itself, or the live view it is (`MadeView`), which reports for its own version that it is drawn or why it did not load, with Try again, a mockup held for the live pane it stands in (`MakeMockup`, by `FaceSourcePages`), and the Make read status |
| `WorkPaneSenseView.swift` | Shared Sense page and sealed revision-bound WebKit event leaf |
| `WorkPaneState+Beside.swift` | Following is showing beside, never going: the page or item the open conversation's running turn is on (`BesideAttention`, read from its `nowOn`) stands in the Work pane while "The window follows me" is on and the HUD is not up, and what stood there comes back when the turn ends or its attention leaves; only where the pane fits beside a whole transcript column (`room`, said by the chat), so no line of it moves; the user's hand wins for the turn: a pane they closed, opened, pressed or have the keyboard in is theirs, and the thing they look at and a pane they took out never give way |
| `WorkPaneState+Made.swift` | `pickMade` respects the user’s pick. The Work pane and HUD report the mounted piece through `MadeSeen` and `MadeSightHeard`. `settledMade` waits for that report on the current shelf and checks a shown picture against the preview and drawing before answering. Closing, covering or stopping ends the wait. |
| `WorkPaneState.swift` | What the Work pane shows and whose it is: its tab, open or closed, the turns the user closed it in and the turns their hand was on it, kept between launches but for a page, a thing looked at and a pane; each piece's picked version with whether the user or the agent picked it; the Make tab opening the wall, and a piece made in a turn opening the pane on that piece, or springing in on the wall and leaving an open piece alone when Make already stands; the panes out of each conversation; the thing the user looks at, held with the conversation whose transcript drew it and shown only in that one (on the Look tab, or in place in Simple), let go with the Look tab falling back to Steps once that conversation is no longer the open one, and never read or changed by an offscreen drawing |
<!-- END GENERATED BLUEPRINT -->

#### AppModel

Directory: `Sources/NativeAgentApp/AppModel/`

See [App](#app) for the body-side `AppModel`.

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/AppModel/ -->
| File | Owns |
|---|---|
| `AppModel+ChatActions.swift` | Chat mutations, regeneration and turn admission through `MacChatTurnRuntime`. |
| `AppModel+ChatSessions.swift` | `AppModel`: Checked chat session transactions |
| `AppModel+ChatState.swift` | `AppModel`: Pinning, running conversations and pruning unseen chat state |
| `AppModel+GraphCapabilityActions.swift` | Production export creation through the Doctor owner |
| `AppModel+MacChatTurnPort.swift` | `AppModel`: `resumeMacChatTurn` mounts checkpoint presentation through the core session delivery owner and lifecycle without forwarding a turn sink; `captureMacWorkContinuation`, `cancelICloudChatTurnForControlHandoff` |
| `AppModel+Onboarding.swift` | `AppModel`: once a chat model can answer, let a new agent say its hello in the open conversation |
| `AppModel+PanelRefresh.swift` | Panel commands and selected freshness reads; `PanelFreshnessOwner` admits receipts off main |
| `AppModel+PersonalitySelfImprovement.swift` | `engine.persona`: Profile/document writes through the persona owner; support and proposals |
| `AppModel+ProviderCommands.swift` | `AppModel`: chat-brain saves and disconnect outcomes |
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
| `AppDelegate+Launch.swift` | `AppDelegate`: Launch, the Services provider among it, turn-safe quit that tells the window whether the user quit or this app is being replaced, ingress retirement and shared sleep settlement |
| `AppDelegate+ProcessLifecycle.swift` | `AppDelegate`: Single-instance checks, launch alerts and login registration, the window process's one door (started as soon as the data is known to be there, when the user brought the app forward or a window of an earlier body still stands, which gets the keys back until the new one relieves it, and joined to the body once that stands; opening it, handing something over, what waits on the user, a notification's reply), the two ways this process asks itself to end (the user's quit, and being replaced) and a memory found in Spotlight opening that memory, or saying it is gone |
| `AppShellMenuPresentation.swift` | `MenuBarStatusPresentation`: Body reachability words and checked rail selection |
| `MenuBarAskItems.swift` | The menu bar's first lines: Ask, which brings up the same chat the shortcuts do, and what the user doesn't know yet, in the words the chat's capsule says it, landing on the same card |
| `MenuBarOpenButton.swift` | Body menu-bar action that opens the main window |
| `MoveIn.swift` | The first screen of a copy opened from a disk image or a temporary place: one button copies it to Applications (the user's own when the shared one can't be written), opens it there and ejects the image; an older copy there goes to the Trash first, a newer one is opened instead, a running one is never touched |
| `NativeAgentApp.swift` | App lifecycle, runtime composition and release of what is held for the user at launch, when the network returns and when a door changes |
| `NativeAgentAppCoordinator.swift` | `ApplicationLifetime`: bootstrap and window destinations; a start only to carry out a Shortcuts action, a service or a notification's reply opens no window (`startsQuietly`) unless the user's own launch brought the app forward |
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
| `NativeAgentNotificationActions.swift` | Native response mapping and mounted dispatch: a pressed notification lands where it points (`destination(in:)`), in the window that is up or in the one it opens, and one whose place is gone says so over the chat; pressing one is how the user comes to know what it told; EngineNotificationActions owns effects |
<!-- END GENERATED BLUEPRINT -->

#### Settings

Directory: `Sources/NativeAgentApp/Settings/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Settings/ -->
| File | Owns |
|---|---|
| `AppQuietLowerOnly.swift` | `AppQuietSettingsHost`, `AppQuietToolHost`: Connector commands; Full Mac ownership |
| `AppQuietSettingsHost.swift` | Owner-declared settings; a phone row holds one signed reading and a change returns both readings |
| `AppQuietToolHost+Mind.swift` | `AppQuietToolHost`: Separate real and inert dream calls; part management |
| `AppQuietToolHost.swift` | `AppQuietToolHost`: `inboxFence`, `inbox`, `provider` |
| `AppSettingsFace.swift` | Settings rows only the Mac app can read (the updater, data reference, build identity, the shortcuts macOS would not register) and their verbs |
| `AppTrustFaceActions.swift` | Mac hosts for Trust, Settings, contact and capability face actions |
| `AppearanceController.swift` | Body-owned appearance preference name; appearance is applied by the window |
| `SettingsDock.swift` | The permission guide is one task: it reads the grant, the System Settings window and, with Accessibility, that pane's list, and ends once, when the user closes it, the grant has been seen, or Settings no longer shows its pane |
| `TrustActions.swift` | Shared Trust preset commands and action outcomes; Trust draws its core face |
| `WorkPane.swift` | Preference names for body-owned Work pane settings; window owns visibility and selection |
<!-- END GENERATED BLUEPRINT -->

#### Shortcuts

Directory: `Sources/NativeAgentApp/Shortcuts/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Shortcuts/ -->
| File | Owns |
|---|---|
| `AskService.swift` | `AskService`: "Ask NativeAgent" in every app's Services menu; files go to the tray, selected words into the hand with the app and window they came from, else a selected picture to the tray, read only from what that app put on the service's own pasteboard and handed over once (`AppDelegate.handOver`) |
| `MemoryAppIntents.swift` | `QueryMemoryIntent` struct; `perform`; pending proposals use the engine's review-eligible reader, spoken as a count and returned as text |
| `MenuBarController.swift` | `GlobalHotkey`: One Carbon handler for the three global shortcuts and one press from summon to push-to-talk |
| `NativeAgentIntents.swift` | Named resident-agent Shortcuts: Ask takes files by the tray's rules (type and size before the bytes), a new Desk task comes back as its id and title, Review Approvals lands on what waits on the user and returns the count, and an action that opens nothing starts the app quietly; NativeAgentDoctorIntent admits and settles runs through the live DoctorFacade |
| `PointerAsk.swift` | `PointerAsk`: the user's global "What is this?" shortcut, on or off in Settings: the words selected in the app under the pointer, or what stands under it with a picture of that spot, go into the hand of the open conversation with the question ready to send or type over (`AppDelegate.handOver`), and nothing is sent; `refused` holds the keys macOS would not register |
| `Shotgun.swift` | Body-owned global Shotgun shortcut and actual motor-event forwarding to the only window |
| `VoiceInputCapture+Chat.swift` | Mac chat voice capture: consent, and the voice that yields to it |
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
| `EvidenceFrame.swift` | Frame what others said between marks longer than any run of that mark inside it, so no words can end the frame, the names of a thing one to a line in the same frame, and find where a prompt's leading frames end |
| `LLMCall.swift` | `LLMCall` carries call identity, request shape and session usage eligibility through `LLMClient` methods |
| `LLMClient.swift` | Provider completion, streaming and measured routing contract |
| `LLMCompatibilityPrompt.swift` | `llmCompatibilityPrompt` |
| `LLMMessage.swift` | Structured messages and content blocks |
| `LLMMessageStreamEvent.swift` | Provider stream events and tool boundary reasons |
| `LLMReasoning.swift` | A model's own thought: one opaque provider item, the route and model it came from, and the digest of what was sent before it |
| `LLMStreamCallInput.swift` | Input for a structured model stream |
| `LLMStreamToolCall.swift` | Streamed tool call shape |
| `LLMToolSchema.swift` | Tool schema, declared local effects and whose words the answer holds |
| `LLMUsageAccounting.swift` | Logical input counts and provider conventions shared by live and persisted usage |
| `PictureCost.swift` | `LLMMessage.pictureTokens`: what a request's pictures cost the model it goes to, each by its own size in that model's patches; one whose size cannot be read costs the most a picture can; `Turn.pictureLimit`: the largest picture this turn's model takes in whole |
| `ProviderCallEvidence.swift` | Payload-free provider lifecycle evidence |
| `ProviderFamilyIdentity.swift` | `ProviderFamilyIdentity` enum; `normalize` |
| `ProviderRequestLifetime.swift` | What one provider request tells its caller: the model is asked, sent, answered, and every sign of life between |
| `ProviderStreamContext.swift` | Trace-only provider stream capture |
| `SSEEvent.swift` | Framed server-sent event |
| `SSEEventParser.swift` | Decode server-sent event bytes into frames |
| `SSEEventStream.swift` | Iterate async server-sent event frames |
| `SystemPromptSegments.swift` | Stable and volatile system prompt segments |
| `WhoseWords.swift` | `WhoseWords`: whose words an answer holds, declared with the action: the app's own facts, a command's output, or someone else's with who and where; an undeclared answer is someone else's |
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
| `NetworkSense.swift` | One path monitor; network-return waits that say when the path is missing, body wakes and attention follow dated path edges, and a sleeping Mac reaches nothing until it wakes |
| `OrganBody.swift` | `OrganBody`: the one body projection (each organ's line, deviation and last completed pass), the felt-memory rule, told faults a pass cleared, and the body read hook |
| `OrganPulse.swift` | `OrganPulse` beats and recording hook; `OrganRecord` derives deviation from the record's newest beats |
| `PersonOnlyWindows.swift` | `PersonOnlyWindows`: which processes are the agent's own windows, two of them while a new one takes over from the one that stood, capture exclusion and input coordination |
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
| `MeaningSearch.swift` | Questions against indexed actions, or one reading of a source where words decide a hit and meaning orders the lines nearest to them |
| `MemoryDisplayText.swift` | `MemoryDisplayText`: prompt rendering |
| `MemoryStrength.swift` | Five-minute feedback buckets and checked ACT-R use reachability |
| `REMReplacement.swift` | The words a night's lesson takes the place of, bound to their source, and how a review says them; with none recorded it says nothing |
| `RecallLexicalNormalization.swift` | `characterEditDistance`, `RecallLexicalNormalization`: the words of a text in any language, cut by the system's word breaker where a script writes them together, those of them that carry the meaning by the system's own grammar, and the system's word forms for recall, distinct from the stable terms of the chat index; Core forwarding to Shared's `fnv1a64` |
| `UserPicture.swift` | Authored USER text, earlier section marks and the one bounded selection of standing facts |
| `VectorMath.swift` | Vector gates, saved vectors read back or said to be damaged, and attention thresholds. `CosineQuery` prepares one query for comparisons across a set of candidates |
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
| `PDFPagesRead.swift` | One reading per verified PDF version and page in a turn, including partial text and the reason for a gap |
| `SeenPieces.swift` | The version of each Make piece this turn read or made last, which is what its next change stands on, else the one it was handed; `make.add` and `make.remove` are held to it, so a version the user changed by hand is never covered unseen |
| `Settle.swift` | `settle`, `WorkDrain`: the Stop law's settlement primitive and lock-held joinable task drain (docs/STOP.md) |
| `Turn+AnswerHeard.swift` | Whether the user takes this turn's answer by ear: set by the door that will speak it, held by that turn alone and told to the agent in one line |
| `Turn+Beside.swift` | What a door knows about this turn's message beside its words (what speech recognition was unsure of, when and where its pictures were taken): held by that turn alone and laid under its words once |
| `Turn+CallLife.swift` | Attach the enclosing call watch to a turn |
| `Turn+CardShown.swift` | What the agent's card showed beside the user's words as they sent them: set by the door the words came through, held by that turn alone and told to the agent in one line as the body's own reading |
| `Turn+Undo.swift` | A script can reverse a step before its conversation row lands. The turn holds those receipts until append. |
| `Turn.swift` | `Turn`: one identity handed to everything serving it; `TurnPart` keys each owner's state; `unseeing` is the same turn for a read made for a pane, which records nothing as seen or read by the turn |
| `TurnBodyLifetime.swift` | Retain an admitted body through shutdown and settlement |
| `TurnDeadline.swift` | Watch call silence, renewal and settlement |
| `TurnPresentation.swift` | `TurnPresentationReducer`: bounded lifecycle evidence without payloads; only the agent's acts are steps, each one identity from start to end |
| `TurnTokenBudget.swift` | Per-turn output allowance, attempt charges and next-request admission |
| `URLSession+CallLife.swift` | Attach request tasks and byte progress to a call watch |
| `WaitingArrival.swift` | `WaitingArrival`: what waits at the next boundary of a session's open turn, published by turn steering for synchronous readers in any module (the dispatch round, the door batch, the Mac hands) |
| `WebReceipts.swift` | Byte counts and digests of the HTTP receipts issued in this turn |
| `WordsRead.swift` | `WordsRead`: whose words a turn and each call in it have read; a call's end gives them to what called it, so a script, an ability and a helper carry the union |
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

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/Storage/`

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
| `DataRootLives.swift` | Where the other lives stand beside a data root, the next one and the earlier ones, so what is fenced in this life is fenced in them |
| `DataRootPaths.swift` | Build canonical chat, conversation view and memory paths beneath a data root |
| `DiskStorageOwner.swift` | `DiskStorageOwner`; Contained retention moves preserve history in Trash. |
| `DurableFiles+FileLock.swift` | `withFileLock`: the file's line in this process, and for a file outside the held root its sidecar too, waited for by the head of the line alone |
| `DurableFiles+JSONL.swift` | Append and read checked JSONL |
| `DurableFiles+RepairAnswer.swift` | `RepairAnswer`: what a repair of one of the agent's own files kept, set aside and preserved |
| `DurableFiles+Replacing.swift` | The one atomic writer: a file is staged beside the one it replaces, cloned from it where the volume can, flushed and renamed over it. It takes the whole new bytes, or cuts a known revision short |
| `DurableFiles.swift` | Read and write checked JSON and settle durable byte writes |
| `Fault.swift` | `Fault`, the one form a fault is read in from the thing that has it: its address and plain name, what is wrong in its own words, since when, the remedy an action's no would carry, and who steered it. Nothing files one. Also who has faults, and `Fault.Moved`: an owner whose fault stands in memory alone says it moved |
| `FeedPolicy.swift` | `JSONLLineCaps`, `JSONLPathOwnedCapPolicy`; Path-owned retention budgets. |
| `FileChangeEvents.swift` | `FileChangeEvents`: bounded cancellable async vnode event bridge with one initial edge only after successful arming |
| `FileChangeWatcher.swift` | `FileChangeWatcher`, `Entry`; Shared vnode, independent cancellation. |
| `FileLockError.swift` | Report checked file lock sidecar failures |
| `FileLockScope.swift` | Track exact held files along a call stack |
| `FileQueue.swift` | One line per file inside this process, in order of arrival: a waiting task holds no thread, leaves when cancelled, and synchronous callers stand in the same line |
| `FolderPlace.swift` | `FolderPlace`: how far a folder's own files have moved, counted by one event stream and by its owner's writes; a held value is current while its place is; a folder that cannot be watched is always read again |
| `InstallPaths.swift` | Install-owned ports, bridge paths and Chrome relay identity, and whether this copy runs from a disk image or a temporary place. |
| `JSONLReadReport.swift` | Report physical-line damage and JSONL selection coverage |
| `JSONLRetention.swift` | Path-owned envelope, capped append and retention cadence. |
| `Kept.swift` | `Kept<Value>`: one saved value at a path, one per path in the process. Read from memory after the first time, edited one at a time, written only when it differs; damaged bytes are refused or started over with a copy beside; its changes are a stream of the new value |
| `KeptReadings.swift` | `KeptReadings`: what an owner worked out of its files, kept for the next life under each file's stamp; another form, or a file that does not read, is worked out again |
| `LockSidecars.swift` | What an earlier version's lock file is, for the clearing and for a copy alike: empty or one process number, in a folder the app writes; each is cleared only while held here, and the root is marked when the pass is whole |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for PersistenceCore diagnostics |
| `NativeAgentWorkspaceRoot.swift` | Byte-exact containment and entry identity; callers own admission. |
| `NativePrivateFile.swift` | `NativePrivateFile.write`: atomic private-file replacement with 0600 at creation, without a chmod exposure window |
| `OncePerPeriodReservation.swift` | `OncePerPeriodReservation`; Locked durable periodic admission. |
| `PersistenceCoreError.swift` | Checked persistence failures and error wording |
| `PersistenceDataRoot.swift` | Resolve process data roots, checkout stamps and required conversation folders |
| `PhysiologySelfWriteRegistry.swift` | `PhysiologySelfWriteRegistry`: loop snapshots and bounded, descriptor-verified file mutation generations |
| `RegistryTimestampSortKey.swift` | Absent dates stay undated; malformed dates throw. |
| `Repair.swift` | Owner-issued remedies, reconciliation and honest terminal outcomes. |
| `RootHold.swift` | The one lock on a data root: a body takes the folder at launch and holds it until the process ends, so nothing inside it needs a lock of its own; a body that is quitting shares the lock, so the next one can tell it from a body that stays; a life exchanged for another is held before the exchange |
| `SnapshotTailOpLog.swift` | `SnapshotTailOpLog`: shared base-plus-tail replay, feed integrity and bounded compaction bookkeeping |
| `StoreChangeBus.swift` | `StoreChangeBus`: process-local multicast store invalidations; files remain authoritative |
| `VerifiedPath+Trash.swift` | The exact entry macOS moved to Trash and its identity across a rename, checked without following the final link |
| `VerifiedPath.swift` | VerifiedPath owns symlink-refusing descriptor-relative path walks, opens and file transfers |
<!-- END GENERATED BLUEPRINT -->

#### DeviceSyncState

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/DeviceSyncState/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/DeviceSyncState/ -->
| File | Owns |
|---|---|
| `ICloudSyncStatePaths.swift` | `ICloudSyncStatePaths`; Local bookkeeping and read-only bridge health. |
| `PhonePlaceHistory.swift` | Read and retain bounded phone place history |
| `PhoneSenseHistory+SetupCheck.swift` | When the phone last found its sense setup unchanged, kept beside the setup it speaks of |
| `PhoneSenseHistory.swift` | Bounded phone evidence preserves each source and the first movement after known Mac input. |
| `PlaceFix.swift` | `PlaceFix`: where the Mac, the phone or the saved home is, as every location read answers it |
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
| `Reach.swift` | How far one list read goes: a page for a mind, all that was asked for a running program |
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
| `CredentialFileLock.swift` | Synchronous locking in the file's line, with a real sidecar for a file outside the held root, such as a credential another program uses; shared sidecar acquisition |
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
| `AnswerForm.swift` | `AnswerForm`: an answer's declared fields as the agent reads them, a kind spelled out once and named after; an action that answers one of several things says each |
| `AnswerRecorder.swift` | Reads an answer struct's own decoding for its field names, types and which may be missing |
| `DoorAnswer.swift` | `DoorAnswer`: the struct that writes an action's answer is the form it declares, snake_case, a missing field left out; `DoorThing`: a kind the agent handles in more than one action; `Either`: an action whose arguments decide which of two answers it gives |
| `JSONRow.swift` | `JSONRow` checked stored-object reads; required/optional typed fields and named malformed-row errors |
| `JSONValue+Accessors.swift` | Typed JSON extraction, explicit defaults and coercion, and unknown-field handling. |
| `JSONValue+Difference.swift` | The first place two JSON values part, in words |
| `JSONValue+Document.swift` | Decode exact stored documents and describe differences |
| `JSONValue+Schema.swift` | Validate JSON schemas and values |
| `JSONValue+Serialization.swift` | Readable JSON text, compact model receipts with the verdict first, and plain ASCII bytes for files, digests and signatures |
| `JSONValue.swift` | Parse exact JSON bytes and project JSON values and Codable shapes |
| `PageAddress.swift` | A face link as an identity only for the kind that lives there |
| `ToolSchema.swift` | Check tool schema requirements |
| `WhoseWords+Answer.swift` | Read an answer by its declaration: the label its words carry with who and where, the words themselves, and the labels a saved record already holds |
<!-- END GENERATED BLUEPRINT -->

#### Memory

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/Memory/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/Memory/ -->
| File | Owns |
|---|---|
| `MemoryRoot.swift` | `MemoryRoot`: a telling, its attested teller, its steering principals and whose words were read before it; codec, union, lines and short lead form |
<!-- END GENERATED BLUEPRINT -->

#### PersonDelivery

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/PersonDelivery/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/PersonDelivery/ -->
| File | Owns |
|---|---|
| `NotificationChannelPreference.swift` | Shared delivery-admission preferences. |
| `NotificationDeliveryOutcome.swift` | One door's delivery, its quiet-hours deferral or its wait for the user to leave without knowing; recorded intent is not transport acceptance |
<!-- END GENERATED BLUEPRINT -->

### SenseCore

#### AuthoredCapabilities

Directory: `Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/ -->
| File | Owns |
|---|---|
| `AbilityRounds.swift` | One count per tool round for each version and each input it ran this turn |
| `AbilityStore+Accounting.swift` | Ability accounting, durable run evidence and learned input projection |
| `AbilityStore+Catalog.swift` | Checked inventory shared by part calls and redacted accounting projections |
| `AbilityStore+File.swift` | Sealed ability file reads, hashing and filesystem validation |
| `AbilityStore+LastRun.swift` | How an ability's last run went, read from its own row: what failed, since when, who steered it and the remedy; a run of the selected version that goes well ends it |
| `AbilityStore+Notebook.swift` | Keyed notebook state, default part entry (`fill` writes it for whoever saves the ability), TTL, revision and change notices |
| `AbilityStore+RunRows.swift` | Run accounting saved as one row for each ability, so a run writes its own ability's row (`writeRow`, `RowStore`) and publishes one snapshot; the earlier file of all of them is taken over whole |
| `AbilityStore+Seed.swift` | `AbilityStore.seedFunction`: one function as the shipped or authored source shows it |
| `AbilityStore+StateRepair.swift` | Check, preserve and restore ability accounting without changing ability authority |
| `AbilityStore+Storage.swift` | Checked identity-matched file/state encoding and recovery validation |
| `AbilityStore+Wakes.swift` | Recorded run origins, scheduled wake claims, what each unasked wake came to (ran, partial, refused, interrupted or failed) and the recent usage read from them |
| `AbilityStore.swift` | Sealed ability files, lifecycle, selection and state publication |
| `AttentionNotebook.swift` | The live turn notebook and measured changes commit together, attributed to the program and trial held by the writer |
| `CardCause.swift` | Identity of the approval card that authorized execution |
| `JSONValue+ExactInteger.swift` | Exact JSON integer extraction without number coercion |
| `JSONValue+PartCall.swift` | JSON normalization for authored part calls |
| `OpenURLClassification.swift` | Exact app URL request, declared scheme reach and shared shell-level classification |
| `OwnedProgram+Calls.swift` | Static prelude call and argument inspection, and the answer fields a program reads straight off a call; unknown expressions retain runtime validation |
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
| `OwnedProgramRunner+Residents.swift` | Exact program bindings, warm helper pool and selected resident lifetimes |
| `OwnedProgramRunner.swift` | Authored program analysis, execution and resident lease use |
| `OwnedProgramRunning.swift` | Authored program execution port |
| `OwnedProgramStore.swift` | Sealed program candidates, selection proofs and rehearsal lifecycle |
| `OwnedProgramThought.swift` | Authored program thought output and retained notebook effects |
| `OwnedProgramToolHost.swift` | Tool host admission, execution and nested thought port |
| `PartFace+AboutValidation.swift` | What a face says of pointing and moving, checked: an `about` name (one short line, or a chart series' map of names to its x values), a canvas mark's handle (a line between two ends or a turn between two angles, each end a value), and, over the whole face, that each handle names one row whose control is a number that can move and asks nothing first, that each row shown only by its marks has one that moves it, and, once its calls are bound, that the control is the pane's own to set |
| `PartFace+AskValidation.swift` | An ask's validation: a row's {label, tell?} that holds no control, a canvas item's {tell?, label?} named by its id, label or text, tell at most 2 KB, at most 40 asking items a canvas, its unknown keys, label and tell each a fault of its own at its path |
| `PartFace+Call.swift` | A face call's input to the door: its action and arguments, or, for `place`, the page and item it opens; `readsPlace` is one that only reads (a page or an item on one, never Home, whose items can act) |
| `PartFace+CanvasCraftValidation.swift` | Canvas craft validation: paints and gradients, glow, shadow, blur, blend, dash, text design, width, fit, lines (and the line breaks they allow) and leading, a smooth path's points, group placement and clip (and its fade), motions, unique ids (never echoed) and the moving and asking tally, each cross-field problem of an item its own |
| `PartFace+CanvasValidation.swift` | Canvas block validation: its space and stretch line, and each item's kind, fields, numbers, colours, words and a path's points (a line, quadratic or cubic per point; an image's src and fit among them), groups nested within, its asking and image items counted, every fault collected by index path and field, an item that is no object or of no kind skipped alone |
| `PartFace+ChartValidation.swift` | Chart block validation: its mark, axis words and series (points given, or a bind into one list of its reads on a line, bar, area or point chart; a series' palette ink 1 to 12, refused on a sector or cell chart; a band of low and high, both or neither, low at most high, only on a line, point or unstacked area chart), a sector's one series of parts, its stack, its grid, legend and tick hints, its highlight (one of its series, on a chart of several with an x axis), link (one short line, on a chart with an x axis) and multiples (true only on a line or point chart of several series, never with ticks, legend true or a callout; false always accepted), and its reference lines and bands, x ranges (span) and callouts (at, with its words), each fault collected at its path with the shape it takes, a series or reference that is not an object skipped alone, an invalid series list skipping none of the checks beside it, and a bound series' name and bind (a field that takes another list than the first named with both), each tick axis, and a reference's label and tone each judged on its own |
| `PartFace+CompositionValidation.swift` | Composition block validation (stat, gauge, status table, timeline; a new face's block of those kinds refused at admission without its payload, a saved packet's still decoded as before): each field's kind and bounds, a value or a bind for what it must show, a stat's trace a list of numbers or a bind into one list, a stat's tone (good, warn or bad) and better (up or down), a gauge's form (dial, ring or bar), its warn, critical and target within each end it gives (a min left out being 0) with critical past warn (judged only when low_is_bad is a Boolean or left out) and its zones' words (normal, and warn and critical only beside their lines), a timeline event's end (an ISO 8601 instant or clock time of the same kind as its time, not before it, every span in one timeline of one kind) and tone (good, warn or bad), its bind taking time and words with end and tone optional, each bind's field and path, a table's or timeline's rows given or taken from one list (never both, never two lists), every fault collected at its path, naming what is wrong (never a supplied value or path) and the fields allowed for a stray key and otherwise the composition’s shape with an example |
| `PartFace+Faults.swift` | The faults one walk of a proposed face finds: each at its structured path in the face (keys and indexes, shared by the message and repair, a key never read as navigation and quoted JSON-escaped), saying only what kind of thing was given there (never its content) and what that part takes, each teaching said once; one per path, a decode fault dropped where a walk fault already covers its place, the first 12 by location kept with a count of all up to 64, past which no more paths are held and the count reads more than 64; refused as one `bad_face` whose `path` is the first fault's |
| `PartFace+PacketValidation.swift` | Face packet validation (a view's among it) and argument checks as one walk of the whole proposed face that collects every fault (`PartFace.Faults`) rather than stopping at the first: a part refused for its shape (an unknown key, a missing required field, a value of the wrong kind, the kinds decoding would stop on among them) named at its path with the keys that part takes, a part that is not an object or list skipped alone and no invalid sibling skipping an independent check, then each section the walk found clean decoded apart for a fault only decoding finds (a refused subtree never decoded); `admitted` also gives the first fault's path; `admitting` also refuses a new face's composition block without its payload, so a show, its dry run and a page's admission refuse in one pass |
| `PartFace+SecretStatus.swift` | Projects protected field status from the keyring |
| `PartFace+Value.swift` | Face value projection from authored content |
| `PartFace+ViewValidation.swift` | View block validation: its one src (or the read it binds src from), fit, aspect or height, radius, caption, alt and a movie's controls, loop, muted and poster, each fault collected at its path with what is wrong and then the view's whole shape; and the views a face holds, and the live pages and movies among them, counted against their limits at the first view past each |
| `PartFaces+Acts.swift` | Drawn-call admission: a tap's call runs while its row still offers that call (an ask's `page.ask` matched to the face as shown), protected entry, inverse receipts and effect reconciliation |
| `PartFaces+Demands.swift` | Held item and body demands, request-scoped reads and document projection, and whether the app itself decides what a page's rows do (`decides`) |
| `PartFaces+Looks.swift` | When a page is read: registering arms its sources and reads nothing; a source that moved (`changed`) marks the page or the part it feeds; the first one who looks owns one read and the others join it, a move during a read is kept for the next, and only a page somebody shows (a window's reader, or an owner that says so when asked, `shows`: the phone, a face placing it, a conversation's cards) is read as it moves. A reader that opens it looks (`look`), one that acts on what is held takes the reading that stands (`standing`), one that reads once asks for a reading begun after it asked (`refresh`); a failed reading, or a page that shows live state no source tells of (`signalled: false`), is read again at each look |
| `PartFaces+Marks.swift` | What a page's calls carry to a renderer from the body's catalog: every call a snapshot holds (its face's, levers' and key levers' row actions, controls, cells, children, form submits, reads and asks) loses any `plain`, `looks` or `grants` it arrived with, and a row action's, control's or submit's call is marked again only by the body's catalog answer (`Authority`): `plain` when it carries no authority, `looks` when it only reads, which is what lets a row's own press run it (`FaceRowAct.deed`), `grants` when what it sets is something the agent may do, see or keep, which is what keeps its control on the saved reading (`FacePageSession.drawn`); with no answer installed a control is marked `grants` and nothing else is; a drawing's handles take their controls' marked calls |
| `PartFaces+Parts.swift` | A standing page read by its parts (`PagePart`: one owner's sections, its place among them, and what changes it): every part is read, fails, retries and is read again alone, what is read shows at once, a part still being read or failed holds its place by its own row (Try again on it), and an act on a row reads again only the part that row stands in (when a part is read: `PartFaces+Looks`); a part whose source changed (`changed`) gives the section holding its opened rows a new revision, so an open item is read again and a closed one is not |
| `PartFaces+Sight.swift` | Which pages a window reader holds on screen now (a reader reading a page ahead of the pointer's click is fed but never counted as seeing it, one that shows only a page's title holds it without seeing it), told to the one owner that asks when a page comes into or leaves sight, and the feeder an agent's own page's notebook passes through before its face reads it |
| `PartFaces.swift` | Face page registration, catalog and snapshot publication, with actor-held sources and demands (when a page is read: `PartFaces+Looks`); every snapshot it keeps and sends is marked (`PartFaces+Marks`) by the body's catalog answer once installed (`marks`, which marks what it already holds under new revisions); a snapshot's revision only grows, so a reader can tell a reading as new as the one an act answered from; a reader leaving stops delivery and leaves the slot the Face holds, and only a page its owner removes leaves the feed |
| `PartReachGrant.swift` | Sealed part file reach grants and their path checks |
| `PartTrial+Inputs.swift` | The same work across two retained versions, by public contract and input. Paths describe what ran. Each input owns its measured turns, including older turns only when all the version's runs identify that input |
| `PartTrial.swift` | `PartTrial`: the trial judge over two version tallies, decidability and the candidate test; pure, no I/O |
| `Parts.swift` | `storedRows`, `rows`; One part reader; display projections never write back; row-local name damage |
| `PersonAct.swift` | User act evidence held for tool dispatch and delivery |
| `PlugFrame.swift` | Length-prefixed framing codec and payload bounds for the program host |
| `ProgramProgressWindow.swift` | Progress window for an authored program invocation |
| `SkillRunContext.swift` | Hand-back refusal for authored program runs |
| `Turn+AbilityAccounting.swift` | Turn-held ability run source used by accounting |
| `Turn+PersonAct.swift` | Turn-held user act and approval card cause |
| `Turn+ShownRequest.swift` | `ShownRequest`: the request an alert showed, its id and the fingerprint made with its words; the turn of a press on that alert holds it, and `ApprovalInbox.resolve` compares it once, under the lock that writes the decision |
| `Turn+Skills.swift` | Turn-held part identity, host call, file reach and ability rounds |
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
| `LoopScheduler+Health.swift` | What stands wrong with the loops and the organs in memory, told to the readers of faults when it moves and never on a healthy tick |
| `LoopScheduler+History.swift` | LoopScheduler durable run/completion history, first-seen stamps, organ pulses and ordered checkpoints |
| `LoopScheduler.swift` | Loop registration, timer lifecycle and tick scheduling |
| `LoopStatusEvidence.swift` | WatchdogStatus wire encoding, scheduler LoopState, LoopStatus and event-listener health evidence |
| `LoopTickOutcome.swift` | Loop results, pending work and failure receipts |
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
| `ExperienceStore+Acts.swift` | What was born since a time, by kind, kept with each new row in its place, and acts read by their ids or by everything a cause led to |
| `ExperienceStore+Answer.swift` | Commit an answer, its route and the heard turn's settlement together, behind earlier writes to either identity |
| `ExperienceStore+Asked.swift` | A question put to the record: which rows, grouped by one facet, and the tally that answers it (how many, first, last) counted where the rows are kept |
| `ExperienceStore+Attention.swift` | Committed happenings, what came back to a conversation since a time, the ones with words not yet held against what is open, and causal and own-hour moment writes |
| `ExperienceStore+AttentionSettlement.swift` | Checked attention membership, reading claims and atomic terminal settlement. |
| `ExperienceStore+CaughtUp.swift` | How far the user has caught up in each conversation: a time that only moves forward and says nothing of any one matter; a record from before it starts at the user's last message in each |
| `ExperienceStore+Causes.swift` | From an experience back to the turns that caused it, each by its conversation and runs: a promise to the exchange it was made in, a returned answer through the message that asked |
| `ExperienceStore+Circulation.swift` | Publishes the checked open and recent experience view from the shared fold; one experience by its id |
| `ExperienceStore+Deeds.swift` | What each act that came off says of itself, asked of an index that holds only that, so what the agent has done is known without opening the calls it was done with |
| `ExperienceStore+Delivered.swift` | A return's saved batch and the time it opened, by delivery identity |
| `ExperienceStore+Detail.swift` | The one commit, detail storage, exchange lookup keys, quiet maintenance, retained attention provenance and off-disk snapshots |
| `ExperienceStore+Exchanges.swift` | Which saved exchanges are the user's or the agent's own, answered and steered by no one else, checked against the heard and answer records for their projected turns |
| `ExperienceStore+Fold.swift` | One streaming fold for recorded experience, what the user came to know (an Inbox card marked read, or a delivery let go as read or answered, before that had its own event reads as known), dated obligation history and current open work |
| `ExperienceStore+Held.swift` | What the record holds in memory: open and recent experience, births and the model-call mark. A commit's rows are taken into it, each in its place, and told to who reads them; a write that failed or whose end isn't known, or another file in the record's place, empties it |
| `ExperienceStore+Meetings.swift` | The asks the agent has met: only what the record does not hold is stored (each ask's vector, what was offered with it); everything else is joined from `heard`, `act` and the later work on a challenged object. The opening and the night read the same work, leaving out automatic acts, settlement and calls steered outside the audience. The same ask again is always met. An ask a memory served keeps its vector current however old it is. Letting a conversation go takes its meetings, and them out of the memories they were served by, and keeps them from being made again |
| `ExperienceStore+MessageTurns.swift` | One read of the turns named by transcript references and their dispatches, restricted to the messages’ conversations |
| `ExperienceStore+Obligations.swift` | Open obligations, which of some ids are on record at all, checked absence of claims, birth claim matches and unweighed happenings |
| `ExperienceStore+Owed.swift` | Queued writes as values; one storage refuses stays owed in `owed_writes.jsonl` and lands first; an unreadable journal holds every newer write durably behind it |
| `ExperienceStore+PlanReadings.swift` | Fold only the private allowance observations retained with model calls |
| `ExperienceStore+Served.swift` | Where each memory has served: the newest eight asks a reply stood on it and the newest eight it was passed over for, each kept as the ask's turn with a comparable reading and strength when known, whose vector and audience stay in its meeting; a use takes back what was passed over for the same ask, an ask without a vector teaches nothing, the asks an opening is compared with are held ready, and what the user's own asks made of some memories is counted |
| `ExperienceStore+Tried.swift` | Attempts in time order, from the first named failure for lessons or over all time for Desk, once however many receipts it left: the turn it was made in, whether it failed and with what code (an unlabelled failure is its own), the lessons that stood beside the agent then and the hand that answered, read from the acts themselves. What the body did by itself and what another act did inside itself is no attempt of the agent's, nor is a call that waits for the person |
| `ExperienceStore+WorkPaths.swift` | Latest file and working directory evidence from successful acts in the retained record |
| `ExperienceStore.swift` | Experience actor, committed writes through the shared fold, delivery, observation and database setup |
| `Flow.swift` | Records and reopens unfinished work by scope, preserves landed positions and settles completion or abandonment |
| `ForPerson+Known.swift` | Whether the user knows a matter, when and by what evidence: only what showed it, opened it, read it aloud or was answered retires it, and knowing it retires alerts while a requested reminder keeps its chat copy. What predates the last two days the user spoke or stands behind a reply seen in that conversation is quiet without being known. An alert pinned to this Mac is told on the Mac and nowhere else |
| `ForPerson+Reading.swift` | What ForPerson's reading holds: open matters, what the user does not know yet and Inbox rows not put away whatever their age, then the 500 most recently touched settled rows and 500 of delivery traffic, chosen in one read at launch and kept incrementally; every matter born from one source, read whole |
| `ForPerson.swift` | Delivery and settlement at the original destination; restore once, share ordered matters, refresh Inbox cards and readers only on row changes and resolve exact matters durably by id |
| `Matter.swift` | Inbox matter projection and its available delivery routes; `shown` is the fingerprint of the request its words were made from |
| `Meeting.swift` | One ask, its audience, calls with typed changes, challenged work and its repair, and the packed ask vector |
| `Owed.swift` | Nonperson obligation births preserve supplied steering; existing debt settles independently |
| `ServedAsks.swift` | `ServedAsks`: one audience's asks in one vector space, and which memories each of them stood on or passed over; a new ask is near one when their likeness stands out past the best that chance gives among them, or when it is the same ask again, and only memories with no retained use carry a past reading to a near ask |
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
| `SenseEntry.swift` | `SenseEntry`: a sense as every action that reads, switches or drops one answers it; `SenseVersions`: its selected version and the ones kept |
| `SenseEntryProgress.swift` | First-entry progress state and observation |
| `SenseFailure.swift` | Coded sense failure and readable error projection |
| `SenseHelperProcess+Material.swift` | Bounded file and package material conversion for the existing sense helper |
| `SenseHelperProcess+Watch.swift` | Source observation lifecycle, change delivery and watch draining |
| `SenseHelperProcess.swift` | Sense helper request framing, admission, reply service and settlement |
| `SenseInteractiveView.swift` | Retained interactive view and bounded text |
| `SenseLiveWatch.swift` | Live watch identity and report port |
| `SenseMaterial.swift` | Admitted native page or bounded source material, and the file a source address names |
| `SenseMemoryProvenanceSink.swift` | Port for carrying sense provenance into memory |
| `SenseNativePageSource.swift` | Native sense pages source port |
| `SenseNativePages.swift` | Bounded projection over native sense pages and rows |
| `SenseNews.swift` | Sense source change and generation notice, with whose words it carries |
| `SenseNewsBoard.swift` | Bounded deduplicated news; checked persistence precedes publication, and each new item is a world happening that carries the content it is heard by and whose words those are |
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
| `CanvasFile.swift` | A whiteboard, the table or a picture drawn whole on white paper, written as one PDF page or a PNG |
| `DocumentFile.swift` | A document leaving Make with its pictures, on the region's paper: as a Word file (`WordFile`) or as numbered pages of PDF |
| `DocumentPicture.swift` | A picture a document names, read once for the file it leaves as: whatever can be looked at drawn as its first picture, a picture written in the words themselves too, kept as PNG or, once that is heavy, as JPEG; and which pictures a document names |
| `DocumentWords.swift` | A document's words set as they read, in one typeface (Charter, code in Menlo): headings, lists, checkboxes, tables read as the chat reads them with each column's alignment, code, emphasis, links and its pictures where they stand, each at its own size or as wide as the page has room for; a picture that isn't there said by its name in its place |
| `JournalEntry.swift` | A Studio journal entry and a filed consult as the agent writes, recalls and corrects them |
| `KeptCopy+Smaller.swift` | The smaller copy a door that carries only so much sends in place of a film, a sound or a picture: made once beside the kept copy, the largest that fits, and used again; the kept copy stands untouched, and what has no smaller form has none |
| `KeptCopy.swift` | The one copy of a file's bytes that leaves the app, in a folder named by those bytes: written once or cloned from a file of any size, used again only while it still holds them, and checked at the moment it is sent |
| `MakePage.swift` | An HTML page made whole: the pictures, styles, fonts and scripts it names beside it are taken into the page itself, each under the reader's own access check, and what could not be taken is named |
| `MakeRegistration.swift` | Pictures an image run just made, by path, each with what it was made from |
| `MakeStudio+Change.swift` | What changed between two versions of a board or sheet, in the words a person would use, and the check that a version the user changed by hand has been seen before anything is laid over it |
| `MakeStudio+Coming.swift` | What comes with a version: the path it was made at, by which the next file from there finds its piece; the files it was made from, cloned beside it read-only as they were and never rewritten, so the same bytes from other sources are a new version; the pictures a document names kept with them, found again by the name it gives them, and those that are not there named; and the words said of what changed |
| `MakeStudio+Contents.swift` | What a piece holds, part by part: a board's and a view's own elements, a table's rows and a document's paragraphs and marks, each with an id that stays with it from version to version and the hand that last changed it, written back so nothing else in the file moves |
| `MakeStudio+Evidence.swift` | The ordered, text-free addresses a version was checked against, their exact windows, coverage and revisions, and the scoped reads that can open them |
| `MakeStudio+Export.swift` | One version of a piece leaving Make: cloned byte for byte at any size, a film as the one video its places make, or written as the file others open (rows to Excel or CSV, a view's only as that version draws them, a document with its pictures to Word or PDF, a page to PDF, a board or picture to PDF or PNG), and where it went; a file shown to the user kept as its piece's next version, the piece named or the one made before at that path, and never twice for the same bytes from the same sources |
| `MakeStudio+Kind.swift` | What a file is, from its bytes: its type, and the refusal of a file whose name promises something its bytes are not |
| `MakeStudio+Landed.swift` | Why a piece exists, what was done with each of its versions (attached to a reply, copied, saved out, opened by the user, used to make another, picked over a newer one), kept as facts beside the piece with no score, and the few earlier pieces nearest to a new one with how each landed |
| `MakeStudio+Making.swift` | What a picture was made from: the pictures used (ref and version, or file), the settings asked for and what came out, and where each of those pictures is now |
| `MakeStudio+Measure.swift` | What a made version is, read once from its own file: its type, its size, a video's length, and the title written in it |
| `MakeStudio+Name.swift` | A Make piece's one name, the same for all its versions and everyone who names it: the title written in it, else the file name it was given, else the first few words it was asked for with, else its kind and day |
| `MakeStudio+Place.swift` | A reply's chosen version or a verified original or export in its own Make folder, and the exact rendition a mark names |
| `MakeStudio+PutBack.swift` | Restore a removed piece as one folder under the shelf lock, keeping the current piece's links on a name collision |
| `MakeStudio+Reading.swift` | What the agent reads of Make: one piece with its versions (what each came from, what was said to have changed), its takes and what the user said of it, a film as one row for a place, a page of the shelf, and the few pieces that match words, a kind or a time, older versions included |
| `MakeStudio+Reel.swift` | A film among the pieces: the file each of its takes stands at now, its places as rows with their times, its one video written when it leaves and used again while its places and takes are the same, and the sentence that says how far it is |
| `MakeStudio+Said.swift` | What the user said of a piece as they held it: a pointer to the message, with the version, the area and the moment they held; the words stay in the conversation, one copy |
| `MakeStudio+Takes.swift` | The tries of a piece: what the agent made and opened to look at, kept under the piece's own numbers with the files it was made by, off the shelf until it is shown, sent or chosen, which makes it a version; one gathered into another piece still answers to the address it was given; it joins the piece made before at its path, or the one piece made by a file that was changed since, and otherwise stands by itself, unshown; the version a piece stands at, and what `piece:<ref>` and `piece:<ref>@<n>` name |
| `MakeStudio.swift` | Artifact revisions, the takes among them under the same numbers, edit and dismissal settlement, and a shelf that separates unread items from an unread folder; an edit the user made by hand is written with its own id, and adding that id again returns the version it made |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for Studio diagnostics |
| `PieceWords.swift` | A document's words split into the parts a person would point at (a heading, a paragraph, a list line, a line to cross off, a fenced block) with every space and line end between them kept, so one part is rewritten and the rest stays as it was typed |
| `SheetFile.swift` | Rows written as an Excel workbook: one sheet with its heading row bold and held in place, amounts, grouped numbers and percentages as numbers in their own form, everything else as the words it is |
| `StoredZip.swift` | A ZIP archive of stored members written in memory, for the packages I make myself |
| `StudioCanonLaw.swift` | Studio canon vocabulary, evidence rules and turn provenance |
| `StudioConsult.swift` | Immutable consults and checked errors |
| `StudioJournalEntry.swift` | Strict encounter rows and projected amendments |
| `StudioPiece.swift` | A piece in Make as the agent finds, adds, reads, exports and removes it, and what a read of one gives beside it: its versions, what each came from and what became of it, its parts, or the pieces that match |
| `StudioRecall.swift` | Read-only recall and encounter-intake values |
| `StudioStore+Canon.swift` | Studio canon store, proposal transactions and recall counts |
| `StudioStore.swift` | The Studio's append-only journal, its archive and amendments, filed consults and recall over them |
| `StudioWorkingShelf+Answers.swift` | The private shelf as the agent reads it: each chosen sentence with its corrections, whether its entry still stands and the work it opens |
| `StudioWorkingShelf.swift` | Shelf quotes preserve corrections and read gaps |
| `Turn+Make.swift` | Turn-held edit the user made by hand: the version it was made from and its own id |
| `WordFile.swift` | A document's words written as a Word file: headings as headings, lists, tables, links, emphasis and code as they were set, its pictures inside it, on the region's paper with its page's number at the foot |
<!-- END GENERATED BLUEPRINT -->

#### RunLedger

Directory: `Modules/NativeAgentCore/Sources/SenseCore/RunLedger/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/RunLedger/ -->
| File | Owns |
|---|---|
| `RowStore.swift` | `RowStore`: one SQLite file of an owner's rows, held open once for its place and used by its reads, writes and repair alike, its path checked for links each time; the earlier file its rows came from is made into a whole store beside the place, closed and renamed in without replacing anything, and then leaves, and earlier places that hold them as many files are taken over the same way and stay as they are; so a file in its place without its table is damage, refused with its bytes kept |
| `RunLedger.swift` | Cross-surface run evidence and retained completion ledger |
<!-- END GENERATED BLUEPRINT -->

#### Transcripts

Directory: `Modules/NativeAgentCore/Sources/SenseCore/Transcripts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/Transcripts/ -->
| File | Owns |
|---|---|
| `ArchivedConversations.swift` | `ArchivedConversations`: the archive index held in memory; an archived conversation joins it as its row is written, and the file is read again only when something else moved it |
| `ChatCancelFlag.swift` | `ChatCancelFlag`: Owns live Stop registration, durable named intent and the Quit verdict |
| `ChatExportError.swift` | Transcript export failures |
| `ChatExportResult.swift` | Transcript export location and counts |
| `ChatSessionIndexFile.swift` | `recordContinuityParticipant`, `recordConversationChange`: Durable index and continuity transactions |
| `ChatSessionRetention+ArchiveHistory.swift` | Checked archive restoration under index → transcript locks, the drawings of the conversation's views with it |
| `ChatSessionRetention+PinnedChats.swift` | The pinned conversations, one kept value, protect navigation and retention |
| `ChatSessionRetention+StateExpiry.swift` | Bounded orphan state expiry preserves history |
| `ChatSessionRetention.swift` | Says which conversations are past their time (`pastTheirTime`: empty for a day, or past the newest 200, none protected or spared) and archives one, by whatever reason, under the index lock while its row is the one read then; acknowledged transcript bytes are preserved through one checked read, and the stills of its views, regular files of a showing's name within the size limit and no other, carried beside it, each original removed once its copy is there |
| `ChatSessionScratch.swift` | Locked conversation scratch and one private working-memory slot; a damaged file is kept beside the next write; off-disk backup only |
| `ContactThread.swift` | Locked transcript storage, the one place a conversation's file is added to, each time from a last row that is whole, its rows as their notes leave them for readers below `StandingTranscript`, and shared physical row boundaries |
| `ConversationAnchor.swift` | `ConversationAnchor`, `mayAnchor`: Direct-user anchor; unknown protection holds retention |
| `ConversationHistory.swift` | Exchange identity and transcript provenance; a row is unsteered only when it records no untrusted source and answers no one, the one rule for what may feed the agent's self (its history's lineage and its dreams) |
| `DelegatedReplyEnvelope.swift` | Delegated reply marking, parsing and transcript projection |
| `ExchangeLineage.swift` | One conversation's delivery receipts, answer traces and replacement runs. The receiving turn stays the one that heard the message even when another turn replaces the answer |
| `FramedReply.swift` | The exact words inside a contact row, bounded by its writer or identified by the recorded origin and a complete earlier notice |
| `SessionConversation.swift` | `SessionConversation`: A conversation's kind and helper, from the live and archived indexes |
| `TranscriptNote.swift` | `TranscriptNote`: what is learned about a saved row after it was saved, as a line of its own: a merge patch on the row it names (null takes a field away), that row gone, or a whole row standing in an earlier place (`after`) or in the one it takes over from. `TranscriptLay`: how notes lie on a file's lines, the one rule for every reader: a note lies on the rows of its name written before it, the latest on a field wins, and a row placed after another stands right behind it |
| `TranscriptRowStamp.swift` | Verified speaker and steering stamps; imports attest none |
<!-- END GENERATED BLUEPRINT -->

#### TurnTrace

Directory: `Modules/NativeAgentCore/Sources/SenseCore/TurnTrace/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/TurnTrace/ -->
| File | Owns |
|---|---|
| `AbandonedTurnReconciler.swift` | Discovers earlier or stopped turns, verifies terminals, retires checkpoints, ends as cut off a turn that kept nothing to finish it from, and advances the cursor |
| `AbandonedTurnReconciliation.swift` | Engine-owned checkpoint recovery and cancellation-aware trace flush |
| `AppLife.swift` | `AppLife`: each run of the app, from its own start and goodbye lines in `logs/lives.log`, and how it ended: a goodbye, the report macOS wrote (`SystemReport`), or neither. How the last run ended is a beat of the body, felt once, and a goodbye clears it |
| `EncodedPrefix.swift` | Fits the largest encodable prefix under a byte budget |
| `SessionIdentityLedger.swift` | Retained session identity evidence and source diagnostics from each transcript's rows as the history index holds them, at the revision on disk |
| `SessionIdentityTrace.swift` | Session identity events, mint sites and trace attribution |
| `SystemReport.swift` | `SystemReport`: a report macOS wrote because it ended this app, read from the ones it keeps (a crash, a kill for memory, a kill for overuse) as when, why, which part and which build. A report of overuse that ended nothing is none |
| `Turn+Trace.swift` | `Turn` parts TurnTrace owns: the reply row the surface already draws and a reader of the envelope's trace route |
| `TurnCheckpoint.swift` | Persisted checkpoint and turn identity for interrupted work; which turns have one is read from disk once in a life and kept by every write, removal and setting aside |
| `TurnFirstRenderRegistry.swift` | Bounded single-claim first-render correlation and publication |
| `TurnInspectorFeed.swift` | Actor-owned turn marks, read when a phone summary is made, whole events only while someone watches, selection-keyed faces and phone summaries through LatestRead |
| `TurnInspectorGrouping.swift` | Mac Inspector usage coverage and bounded redacted rows from persisted evidence |
| `TurnMarks.swift` | What today's and yesterday's turns leave standing, asked of the record by column: when, what kind, where from and each model call's measure |
| `TurnSummaryComputer.swift` | Content-free phone summary metrics, projection and transport budgets |
| `TurnTraceBus.swift` | Bounded live/disk queues; durable terminals and scoped flush |
| `TurnTraceContext.swift` | Trace-only correlation; reply-row identity is held on `Turn.replyRow` |
| `TurnTraceEvent.swift` | Bound canonical events using UTF-8 limits and JSON escape bounds, retaining receipt evidence and a dispatch's kept call (`called`) whole |
| `TurnTraceGrouping.swift` | Stable turn grouping and checked trace measurements |
| `TurnTracePersistLane+Calls.swift` | Filter kept calls by conversation, time, turn and receipt before the newest-first limit |
| `TurnTracePersistLane.swift` | The one trace writer and reader of the record's details; terminal notices; the verbs the agent comes back to and how often each was done (`Deed`) |
| `TurnTraceRecentReader.swift` | Recent trace queries, turn and timestamp bounds before selection, and bounded session summaries |
| `TurnTraceRedactor.swift` | Redacts trace text and structured fields for retained evidence, and a schema, whose fields' names stand as declared |
| `TurnTraceThinkingReader.swift` | `TurnTraceThinkingReader`: Recorded model/turn counts in local day buckets |
| `UsageAnswer.swift` | Retained model calls by the requested facet with separate measurements per provider, model, input convention and OpenRouter key source |
<!-- END GENERATED BLUEPRINT -->

### DeskCore

#### Desk

Directory: `Modules/NativeAgentCore/Sources/DeskCore/Desk/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/Desk/ -->
| File | Owns |
|---|---|
| `Cadence.swift` | Decode and encode checked recurrence |
| `DeskAim.swift` | What the user would call a piece of work finished: when it is met, what it is compared against and what would end it unmet, read from the older spellings of the same thing |
| `DeskBoardLayout.swift` | `DeskBoardLayout`: active work and the pursuit lane; `DeskPage` reads a stored timestamp |
| `DeskChoice.swift` | The version a piece of work chose for its aim: one exact version of a made thing, or words; what it is called, what the latest is and whether it still stands in Make |
| `DeskCirculation.swift` | The Desk as a page reads it: the board, its counts and the plan, good until the next deferral ends |
| `DeskClock.swift` | `DeskClock` enum; `nowISO`, `commitStamp` |
| `DeskCompactionBase.swift` | Check the persisted Desk fold base and round trip |
| `DeskContinuation.swift` | `DeskContinuation`; life-stamped resumable work, stopped/restored projection; receiptIsUnresolved and toJSON |
| `DeskDayWindow.swift` | `DeskDayWindow`: the two-hour window of a Desk day, its key and its end |
| `DeskError.swift` | Describe checked Desk failures |
| `DeskFeed.swift` | The Desk fold and journal counts held between writes |
| `DeskHeld.swift` | `DeskHeld`, `DeskStore.now`: one folded Desk per data root in memory; a write takes it out and puts back what it saved with the journal's stamp then, so a reader sees committed work or waits for it and the Doctor reads the journal again only when something else changed it |
| `DeskHolds.swift` | Stopped-run reservations backed by retained checkpoints under the Desk feed lock |
| `DeskItem+OwnThing.swift` | An own thing: the cares it grew from, whether the agent let it go in a round of its own, its time ran out or the user refused it, when a second empty round lets it go and the results to open |
| `DeskItem.swift` | Derived work and explicit progress; statusDescription shares persisted wait truth |
| `DeskJournal+Compaction.swift` | Publish and replay one checked previous Desk compaction generation |
| `DeskJournal+Returns.swift` | Read the step at each older delivery in one ordered pass over the covered journal generations |
| `DeskJournal.swift` | Locked multi-op `commitUnlocked`, ordered stamps, feed integrity and compaction |
| `DeskLeft.swift` | What a round of an own thing left, read from its acts: something made, something found out or something the agent can now do, its words, the answer that left it, the place that opens it and when |
| `DeskModels.swift` | Shared Desk enum vocabulary and JSON scalar interpretation |
| `DeskNagConfig.swift` | `DeskNagLane`, `DeskNagPanelModel`; canonical nag scope interpretation |
| `DeskNextMove.swift` | Resolve a Desk item's next party or event for attention, pickup and readback; a wait saved only in words, which no row can answer, is read as the agent's to take up, with those words kept as a note |
| `DeskNonTerminalRecord.swift` | Decode and retain persisted live Desk rows |
| `DeskNotify.swift` | Desk notification facts from indexed items and direct blockers, native consent and locked settlement against the current feed |
| `DeskOperations.swift` | `DeskOpBody`: complete ops and explicit clears; `updateTitle` commits refs atomically |
| `DeskPage+Text.swift` | `DeskPage`: compact board and exact-record text, sequencing segments and duration presentation |
| `DeskParking.swift` | `DeskDeferPreset`; deferred-work interpretation |
| `DeskQuickAction.swift` | `DeskQuickAction`: Desk tool names and dispatch arguments |
| `DeskRef.swift` | Stable Desk references and their persisted tagged-union identity |
| `DeskRefActions.swift` | `DeskRefAction`, `DeskRefAffordance`: reference open destinations and copy text |
| `DeskReview.swift` | The review boundary a saved Desk note carries, kept so the note loads and writes back whole |
| `DeskRound.swift` | How the last round of a piece of work ended (it made something, it looked fresh at what stands and found it not there yet, it landed nothing, what it set going is still running, the user stopped it) or that the work was handed back since, when, the newest thing it left, what an own thing last left, the outputs the work promised that its rounds have made and which revision of each a later round has looked at; a stop stays until it is handed back |
| `DeskSequencing.swift` | Direct blockers for current work and full dependency plans for readiness |
| `DeskState.swift` | Append-only archive records and materialized Desk state formats; `matching`: the one reading of an item's name |
| `DeskStep+SourceTime.swift` | The Calendar occurrence or Reminder behind one resolved time, its last reading and the locked move or release of that step |
| `DeskStep.swift` | A step's words, moment, aim and the version chosen for it, with a promise's quoted evidence, origin, watch reporting, occurrence and stored identity kept distinct, and whether it still says what was first asked |
| `DeskStore+ArchiveQueries.swift` | Work seen from this life and with no wait that only words hold, hierarchy checks and archive reads; carried settlement can update an existing archive receipt. |
| `DeskStore+DependencyTransitions.swift` | Dependencies, hierarchy settlement and locked revalidation |
| `DeskStore+Reduction.swift` | `DeskStore.Reduction`: fold saved rows into the Desk; `aliasSeq`, `orderByAlias` |
| `DeskStore+WorkTransitions.swift` | Locked work creation, bounded reservations, idempotent receipts and `updateTitle` |
| `DeskStore.swift` | `DeskStore`, `currentRevision`, `continuation`, `setContinuation` |
| `DeskThing.swift` | One thing an act was about: its path or place, the exact revision that stood there or that nothing does, whether the act changed it and whether the words of the work name it; the one reading of a file, a folder and a piece in Make as such a thing, another agent's session and a web page as they stood when they were read, whether one still stands as it did, whether it is scratch in the Mac's temporary folders, and when a look at one shows what stands: the exact revision, or for what is gone its name or the listing of its folder |
| `DeskWaitRow.swift` | `DeskWaitRow`: the row a piece of work waits for, by who, what kind and about what, the one text of what each kind takes, which field does not fit, whether a committed experience is it, which one message of the agent's a wait is bound to, the letter or text a person's address or number is matched by, and which decisions the user made themself |
| `MyQueue+Changes.swift` | Commit queue capture, release, updates and closure |
| `MyQueue+Handled.swift` | Keep on a piece of work the reach of what woke it, the wait its accepted moment answered, the revision its turn handled and how its round ended; an aimed round that landed nothing leaves the user its question, and an own thing whose second round in a row landed nothing is let go |
| `MyQueue+Waiting.swift` | Interpret queue conditions, read card and release evidence, and note the release a moment carried |
| `MyQueue.swift` | Read the queue and retain causal and Desk result identity |
| `MyQueueCarried.swift` | MY QUEUE's per-moment run reservations and owed Desk settlements. |
| `NotifyPolicy.swift` | Decode and encode checked notification policy |
| `OwnerAttentionPolicy.swift` | One owner-attention policy from approvals, Desk waits and inbox choices |
| `PartRunStore.swift` | Sealed bounded checkpoints; rename claims bytes until explicit settlement |
| `PromotionDossier.swift` | Desk notes and typed evidence dossiers for self-authored pursuits |
| `Pursuit.swift` | Durable work attempts and pursuit accounting values |
| `QueueEntry.swift` | One step on the agent's own list as every queue action and Desk read answers it: its words, whose move it is, what it waits on and what brings it back |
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
| `ReplyInfluence.swift` | Saved reply inputs and expressive documents |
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
| `ToolRecord+Unused.swift` | An ability of the agent's own that is on and has not run for a month: when it last ran, or since when it stands without a run |
| `ToolRegistry.swift` | `ToolRecord`, `keepReview`, `reviewedKeepDigest`: checked records; version-bound review |
<!-- END GENERATED BLUEPRINT -->

#### OneClock

Directory: `Modules/NativeAgentCore/Sources/DeskCore/OneClock/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/OneClock/ -->
| File | Owns |
|---|---|
| `ClockRestoreFence.swift` | Restore subtracts accepted instants and canceled declarations from combined debt and keeps source bindings out of occurrence comparisons |
| `OneClock+Acceptance.swift` | Accepted instants grouped by spacing and zone, the local times they settle on a traveling queue, and cancellation of the declaration |
| `OneClock+ZoneMove.swift` | Remember the zone the Mac's clock was last read in, and where and when it moved from, for half a day |
| `OneClock.swift` | Held deadlines, occurrences consumed and owed to their own declaration in one save and offered (a marked declaration's one at a time) until their owner accepts; a scheduled read keeps on its own row that its last read failed, since when and why |
| `ScheduleEntry.swift` | One scheduled read as every schedule action answers it, and the list, creation and cancellation around it |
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
| `PagePress.swift` | `SetOff`: what a step sets off (nothing, sends, buys, deletes, signs in, cannot tell) and the class it has; `PagePress`: the terms of one press on a page, which its card says and a yes to it holds for |
| `PairedPhoneAuthority.swift` | The paired phones, one kept value, and the check its bytes must pass |
| `PeerTurnEffectPolicy.swift` | Untrusted peer effects ask; memory retains provenance. |
| `PermissionLaw.swift` | `PermissionLaw`: posture, class, reach, and Pause and unattended admission by kind of work |
| `ScriptTextRedaction.swift` | A saved script keeps its code: a text in it stands only where it cannot be typed words (the plain value of an argument its named action does not keep secret, a name, an action's id), and every other text is hidden by its length; under a secret argument nothing stands. A script that cannot be read as JavaScript is withheld whole |
| `SecurityCenter+FullMacPolicy.swift` | Origin-aware Full Mac admission and driven-agent launch permission |
| `SecurityCenter+InputScanning.swift` | `SecurityCenter`: audit `redactValue`, using Privacy's canonical detection predicates |
| `SecurityCenter+JSONUtilities.swift` | Resolved workspace containment shares execution spelling. |
| `SecurityCenter+PathPolicy.swift` | `capabilityWritesOutsideAppData`, `pathIsInsideRoots`, `pathLikeStrings`; Byte-exact path reach. |
| `SecurityCenter+ReceiptJSON.swift` | Consent evidence with one verdict, the standing and origin reasons, and any further grounds |
| `SecurityCenter+RegistryReceipts.swift` | `SecurityCenter`: `receiptSummary` |
| `SecurityCenter+ToolProfiles.swift` | Read checked security profiles for native and authored tools, and for a press on a page by what it sets off |
| `SecurityCenter.swift` | Origin-aware checked decisions and retained audit evidence: an act with effects or an approval is on disk before it runs, a read's row rides the trace's next batch |
| `SecurityCenterStatus.swift` | Security policy status and flags |
| `SecurityOriginContext.swift` | Who sent it first, and, for an approved replay, its card and the door it was decided at |
| `SecurityReason.swift` | Typed security refusal reasons |
| `SecurityReceiptSummary.swift` | Summarize a security receipt |
| `SecurityToolAdmission.swift` | Exact-call consent carried from the approval membrane to the app dispatcher |
| `SecurityToolDecision.swift` | Allow, ask and block decision values |
| `SecurityToolEnvelope.swift` | Record effect-time trust and security evidence |
| `SecurityWhy.swift` | The short code a Trust decision keeps for its reason, and the fixed sentence each code reads as; what the standing decides reads as the standing's own sentence |
| `ShellWords.swift` | Shell words, redirects and cuts for Trust, with the literal arguments, literal file redirects and boundaries a file account can follow without evaluating the shell |
| `TrustAccessModeCapabilityCatalog+Read.swift` | Effective grants preserve saved restricted settings. |
| `TrustAccessModeCapabilityCatalog.swift` | `TrustAccessModeCapabilityCatalog`, `normalizedMode`, `macControlPolicy`; Canonical presets. |
| `TrustCenter+Autonomy.swift` | `agentOwnsLevers(turn:)`: whether the agent holds its own levers for this turn |
| `TrustCenter+ChromeControl.swift` | `TrustCenter.authorizeChromeControlEffect`; Fresh authority per effect. |
| `TrustCenter+Defaults.swift` | Canonical scalar defaults shared with typed and phone reads. |
| `TrustCenter+PolicyLoading.swift` | One checked generation; only proven fresh policy bootstraps. |
| `TrustCenter+PolicyModels.swift` | `TrustCenterDefaultWorkspaceRoots`, `TrustCenterError` |
| `TrustCenter.swift` | `getTrust`, `applyPolicyPatchChecked`, `policy(after:on:)` (the policy a patch would leave, by the same merge the write uses); Locked exact-generation writes preserve damaged authority. |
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
| `ActivityAnswer.swift` | `ActivityAnswer`: which apps were in front and for how long, the kept rows and what recording leaves out |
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
| `ApprovalExecutionOwners.swift` | Shared approval execution claims and retained outcome settlement for coordinator and resident drain; the claim is let go when the work ends, and work that did not finish or a result that could not be saved says so on its card |
| `ApprovalFilter.swift` | Approval status and action filter |
| `ApprovalInbox+Askings.swift` | One approval is one asking: a pending one whose asker is gone and that reads the same gives way to the newest in the same write, cancelled as asked again and naming the approval that took its place; one from before this launch that only its own ended run could act on is taken back |
| `ApprovalInbox+ChatReceipt.swift` | Approval receipt rows and healing order; transcript bytes are written through ContactThread |
| `ApprovalInbox+Continuations.swift` | ApprovalInbox continuation claims, recovery and settlement |
| `ApprovalInbox+EffectSpend.swift` | `ApprovalInbox`; the spends, a kept value per file, fence replay, not outcome. |
| `ApprovalInbox+InjectionSpend.swift` | `ApprovalInbox`: `consumeInjectionApproval` |
| `ApprovalInbox+Paths.swift` | Where approvals and their spends are kept |
| `ApprovalInbox+SkillScriptInstall.swift` | Review and bind executable skill script installation |
| `ApprovalInbox+Storage.swift` | ApprovalInbox checked approval row storage and decision writes |
| `ApprovalInbox+Withdrawal.swift` | The agent takes back its own ask while it waits; another agent's ask stays the user's |
| `ApprovalInbox.swift` | Checked approval authority; its decision experience is born as a matter with its doors, then only appended |
| `ApprovalInboxApprovedReplayVerifier.swift` | `ApprovalInboxApprovedReplayVerifier`; Match grant, spend and effect. |
| `ApprovalLifecycleBus.swift` | `ApprovalLifecycleBus`: post-commit fan-out, and which held host call still waits on an approval; no decision authority. |
| `ApprovalRecord+SkillScriptInstall.swift` | Project whether an approval needs executable review |
| `ApprovalRecord.swift` | Checked approval record and its stored fields, matter and receipt projections |
| `ApprovalResolutionProvenance.swift` | Verified approval decision origin and checked provenance coding |
| `ApprovalWords.swift` | `ApprovalWords.call`: a tool call in the user's words, the act, then what it is about as itself, who it goes to before what it says, then every other field. Only a field that holds an agent's identity reads as a name, the one resolved when the approval was filed, with the id beside it; one of the agent's own abilities reads as the name and purpose it had then; a press on a page reads as its terms: the site, what is pressed and the total |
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
| `ActCame.swift` | What a call did (`ActDid`: looked, kept the agent's own record, ran, sent, changed) and what it came to (`ActCame`: done, not done or not known, with one sentence when there is something to say), carried with the call as words; the one reader of a receipt saved before a call said either |
| `ChatToolOutcome.swift` | ChatToolOutcome refusal shaping, fold status and checked outcome classification: a word for work still going (queued, held, waiting) says the act that set it going worked |
| `ToolResult.swift` | `ToolResult`: parse replies once for core decisions and own the names of a receipt's plumbing (the door's stamp, a process run's proof); retain the JSON payload for the transcript and trace |
<!-- END GENERATED BLUEPRINT -->

#### ChromeControl

Directory: `Modules/NativeAgentCore/Sources/MacNerves/ChromeControl/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/ChromeControl/ -->
| File | Owns |
|---|---|
| `BrowserConnectionMirror.swift` | `BrowserConnectionMirror`; Which browser web work belongs to: Chrome on a Mac that has it, connected or not, else the Mac's own; the live link, and the one refusal that carries its Reconnect card. nil is unobserved. |
| `ChromeActiveTab.swift` | Chrome active-tab evidence |
| `ChromeControlChannel.swift` | `ChromeControlChannel`, `ChromeConversationTab`; ordered socket effects; tab/document authority; local preview responses wait at most two seconds. |
| `ChromeControlConnectionState.swift` | Chrome relay connection state |
| `ChromeControlEffect.swift` | Chrome relay effect vocabulary and driver and effect admission rules |
| `ChromeControlHandshake.swift` | `ChromeControlHandshake`; Authenticated relay identity and bounded hello. |
| `ChromeControlRuntime+ConnectionEvidence.swift` | `ChromeControlRuntime`; Historical facts never prove connection. |
| `ChromeControlRuntime+ConversationTabs.swift` | `ChromeControlRuntime`, `ChromeTabTaken`; The tab an action of a conversation runs in, which actions move that conversation, release evidence and the user taking a tab. |
| `ChromeControlRuntime+Reload.swift` | Accept Chrome reload only on a tab-ready reconnect with matching shipped identity, browser PID and birth stamp |
| `ChromeControlRuntime.swift` | Chrome relay listener, handshake ownership, effect authority and teardown |
| `ChromeControlRuntimeError.swift` | Chrome relay startup, handshake and effect failures |
| `ChromeConversationTabs.swift` | `ChromeConversationTabs`; the one owner of each conversation's current Chrome tab, saved in chrome/conversation-tabs.json |
| `ChromeExtensionFiles.swift` | `ChromeExtensionFiles`; Registered/shipped identity and executable digest, and whether a file they were read from has moved since. |
| `ChromeExtensionFolder.swift` | `ChromeExtensionFolder`; Checked staged setup and registered-host refresh. |
| `ChromeNativeHostRegistration.swift` | `ChromeNativeHostRegistration`; Locked registration ownership. |
| `ChromePageView.swift` | `ChromePageView`; whether a Chrome read is the page itself or a look inside it |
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
| `DispatcherError.swift` | Connector dispatch admission failure |
| `LocalToolImage+Reads.swift` | Picture reads that have not fetched pixels yet travel together as one ordered app call, retaining each file's own view |
| `LocalToolImage.swift` | `LocalToolImage`: explicitly supplied image sinks, each handing the pictures it takes to whoever keeps them, and `picture`, the one drawing of any image a model is sent (upright, PNG or JPEG, never larger than its model sees whole; a screen's or window's at least one pixel per point where that fits, sharper when small); only the model copy outlines a held area or rings a pointer, pixels never enter durable receipts |
| `NativeActionDispatch.swift` | `NativeActionDispatch` enum; `dispatchNativeAction` uses `LocalConnectorActions.nativeReadOnly` |
| `PersonaSystemActions.swift` | Workspace reads |
| `PictureFile.swift` | `PictureFile`: a picture on this Mac, as every action that takes, makes or receives one answers it |
<!-- END GENERATED BLUEPRINT -->

#### Dispatcher/Actions

Directory: `Modules/NativeAgentCore/Sources/MacNerves/Files/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/Files/ -->
| File | Owns |
|---|---|
| `FileReadOptions.swift` | Connector file-read mode, limits and admitted image output |
| `FileReadSourceMaterial+ShellLaunch.swift` | Prepare source-material shell launches with the Git read fence |
| `FileReadSourceMaterial.swift` | Classify readable native source material and binary descriptors |
| `FileStanding.swift` | How a named file stands on this Mac, read once at an act: the windows that show it, found by the file itself and not its spelling, whether each holds unsaved changes, which other process has it open for writing, and after a write whether a window shows the new text, said only when what the window reads is what the file holds: any other reading is waited out, then the old text or not known. Every app that owns a window is asked at the same time, for as long as the look is worth; one that doesn't answer, or doesn't name its file, says nothing. A folder stands for the documents inside it. Plain folders, the app itself and files the agent may not read are never spoken of |
| `FileSystemActions+Answers.swift` | What the file and git reads and the file changes answer with |
| `FileSystemActions+DirectoryInventory.swift` | Descriptor-relative directory reads and turn-held ordered listings, including filtered home searches |
| `FileSystemActions+Documents.swift` | The admitted document's version, places and coverage, one search position for a file or folder and the words beside a page |
| `FileSystemActions+Excerpt.swift` | Numbered lines, the last complete lines and whole-source line search of one file; a position seeks its continuation and follows its lineage without rescanning |
| `FileSystemActions+FolderSearch.swift` | One ordered inventory per folder search, reconciled on membership changes, with the child's own next held at the first omitted record |
| `FileSystemActions+GitReads.swift` | Read-only Git commands, sandbox policy and checked receipts |
| `FileSystemActions+Grep.swift` | Descriptor-confined repository search and bounded match framing |
| `FileSystemActions+LineSearch.swift` | Lines, PDF pages and Word paragraphs holding every word asked, the first omitted position, and the nearest by meaning when no line does |
| `FileSystemActions+Listeners.swift` | `FileSystemActions.localListeners`: which process owns each listening local TCP port, read with lsof and no network request |
| `FileSystemActions+Looking.swift` | What a read shows of a file made to be looked at: a movie's frames, a document's pages, a page's screens, a 3D model's sides, on one sheet or one of them by itself, and a part of any picture, as large as the model takes in; only of the file that was let in, and never of a page whose text had a secret taken out |
| `FileSystemActions+MachineAnswers.swift` | What the read of this Mac's state answers with |
| `FileSystemActions+MachineFacts.swift` | `FileSystemActions.systemInfo`: OS memory, power and process readings; per-field gaps |
| `FileSystemActions+Media.swift` | One admitted recording, its size, frames, words and sound, or a close look and levels on the requested stretch |
| `FileSystemActions+Mutation.swift` | Guarded write, transfer and Trash operations |
| `FileSystemActions+Reading.swift` | Descriptor-bound UTF-8 windows and exact bytes, with what a file made to be looked at shows; the PDF and Word permissions stand before every way in; only ENOENT proves absence; metadata-only watches |
| `FileSystemActions+Sheet.swift` | One named picture sheet per page. Each numbered place keeps the revision of its verified original or the reason it could not be seen |
| `FileSystemActions.swift` | Resolve connector paths, scope allowed roots, fence sensitive stores and shape shared results |
| `FilesRead.swift` | `FilesRead`: the revision at which each conversation last read or wrote a file, taken at the read itself (a command that only names a file moves it on only when the file stood as last read), for as long as the app runs, so a change made since by someone else can be said before the agent writes over it; a file it never read, or read before a restart, says nothing |
| `MacFileAccess.swift` | `FileBytes`, `MacFileText`: Checked regular-file IO and lossless bounded text windows |
| `MachineActivity.swift` | Workspace front app and on-demand resource use by live process, attributed through the process tree |
| `ProcessCapture.swift` | `runProcess`: `ManagedProcess` lifetime/group settlement; strict UTF-8 or caller-owned bytes |
| `ProcessDescriptors.swift` | What the processes this user may read hold open: the local ports they listen on and which process has each named file open for writing, asked of every process or only of those named |
| `SecurityCenter+Attachments.swift` | Trust-fenced outgoing attachment admission and descriptor reads |
| `SoundHearing.swift` | What a file sounds like beside its words: how loud it is over the same seconds as a film's frames, where it is silent or clipped, and what macOS's own sound classifier hears in it and when |
| `TrashReturn.swift` | A move admitted for one removal still has to find that entry in the Trash and read it back in its place |
| `VerifiedImageRead.swift` | `VerifiedImageRead`: verified file/Chrome bytes and the same locally recognized words for files and chat without vision |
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
| `MacAppAbilities.swift` | `MacAppAbilities`: the active abilities that reach an app, told by what each declares it reaches, and the line that names them, and the app's own door for agents, wherever the app is looked at or a name in it is missing |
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
| `MacControl+ClosedLoopEffect.swift` | `MacControl`: `actEffectBaseline`, `installActObserver`, `actuateAct`, `settleActEffect`, `cleanupActText`, `composeActReceipt`, `reportActWithoutFrame`, `reportActFreshFrame` (baseline, observer, one forward actuation, event-paced verdict that a press ends as soon as readouts in its window have changed and stand, and a text restore through ordinary act dispatch and receipt settlement) |
| `MacControl+DirectInput.swift` | `MacControl`: `handleKeystroke`, `handleClick` |
| `MacControl+Dock.swift` | `MacControl`: `handleDocked`: an item of the Dock pressed as itself, or its menu opened, through accessibility; the live item is found at the press, and what it brought is read from the screen |
| `MacControl+DocumentObservation.swift` | Document reading and screen text extraction within the existing observation; `MacScreenDocumentRead` carries one screen read from its first frame through the scroll to the report; a web page is read whole from its web area and never scrolled |
| `MacControl+Factory.swift` | Assemble the native Mac control adapters and stores |
| `MacControl+Files.swift` | Fenced Mac file reads, writes, listing, moves and trash |
| `MacControl+FusedView.swift` | Anchor and capture a fused view and publish its exact-window evidence; the picture binds to the inspected window with the app's own pop-ups in front of it; an act whose answer was read twice alike in its window takes none, unless the user's screen preview asks |
| `MacControl+FusedViewRendering.swift` | Fuse image masks, retained text and encoded screen output |
| `MacControl+HandCarry.swift` | `MacHandCarry`: a drag pressed on a window's title area or edge moves or resizes that window by accessibility, after the same check as any press, since the window server takes no addressed drag there, and fails when the window did not move; a drag of anything else is let go once the app shows its drag in flight (a new window at the dragging level), read at frame pace for up to 36 frames, over the window it was meant for, uncovered there and on top, or is taken back to where it started and let go there; a drag that shows none is let go as it is |
| `MacControl+HandEmission.swift` | Deliver hand events under driver, window and secure-field checks; say what went out when hands yield to the person; a click on the menu bar or a Dock item with no window in view goes without a watched window |
| `MacControl+HandGestures.swift` | Plan, admit, emit and adjudicate a requested hand gesture; a gesture in flight belongs to its press: the press is judged before it goes, moves while held and a plain release are not judged again, and a drop's release is judged over its own window (`MacControl+HandCarry.swift`); a hit test that stops at the view holding the target, as in a panel another process draws, lands on the target; an image point on the app's own pop-up over the window is what the image showed; a click in the app's pop-up waits for the pop-up to close before the after-look; a triple-click is three clicks at one point, judged by the text it selects once the selection has the gesture's own shape (a word, a whole paragraph); a key, a click, a hold or a drag is answered by the first difference in its thing (`MacWindowThing+Differences.swift`), where a key and a click on the window's own title-bar buttons also ask it of the window's title and shape; a scroll's wheel is judged at its point against the image like a click; a plain click on the menu bar or a Dock item is not judged against the window in front, and reads back what it brought (an app in front, a window back on screen, a menu or panel); a drag on a window's title area or edge moves or resizes it by accessibility (`MacControl+HandCarry.swift`); a hand bound to a window refuses the screen route, otherwise a hover, a move, a shortcut with no app named and a point on the system's chrome leave the seat for it; letters typed while the app's menu is open go to the menu as type-ahead, with no text field asked for |
| `MacControl+MenusAndClipboard.swift` | `MacControl`, `handleMenu`, `handleMenuPress` (stages `menuPressCommand`, `menuPressValidated` over one `MenuPressState`), `handleClipboardRead` |
| `MacControl+NativeAction.swift` | `MacControl.performAct`, `NativeActLedger`: Native actions share text/hand owners, exact resolved targets, per-event focus checks and effect verification; one act's ledger is read by its verb stages (pointer, dismiss, scroll) |
| `MacControl+Notification.swift` | Notification posting through the app's injected banner exit with truthful unverified acceptance |
| `MacControl+OperationReceipts.swift` | Stored Mac operation settlement, replay, timeout and cancellation receipts |
| `MacControl+Perception.swift` | Checked shallow menus retain availability/coverage for native pages and windowless apps |
| `MacControl+SemanticLook.swift` | Admit a semantic look, rooted at a window named by its title when asked, and carry its anchored window through perception and rendering; a four-verb look names the app's other titled windows; a window that is minimized, hidden or on another Space is said to be, never read as no window; its read ends by its operation's deadline; the Dock is answered with its items by name, another windowless background app (Control Center) with the whole-desktop picture |
| `MacControl+Settlement.swift` | Settlement retains output and unknown effects; refusal audit failures never invent acknowledgement |
| `MacControl+Shell.swift` | Mac shell operation execution and bounded output receipt |
| `MacControl+Spotlight.swift` | Bounded Spotlight file search and partial-result receipts |
| `MacControl+TextAcknowledgment.swift` | Wait for focus and editable text delivery evidence; text the app altered as it arrived ends the wait once the app has gone quiet |
| `MacControl+TextEditing.swift` | `MacControl.typeText` and its stages `typeTextAppending`, `typeTextContinuing`, `typeTextWithAX`, `typeTextWithKeys`: One writer; event-judged focus and selection acknowledgement; an insertion goes only over the text and selection it read, read once more if they moved and refused if other text is selected by then |
| `MacControl+Volume.swift` | Mac output volume changes and readback |
| `MacControl.swift` | Mac control dispatch, admission, operation ownership and settlement |
| `MacControlActionRoutes+PlatformPolicy.swift` | checked Trust policy provider |
| `MacControlActionRoutes.swift` | Canonical MacControlResult dispatch receipts and bridge action paths |
| `MacControlAnswers.swift` | What the Mac's own controls answer: an app's menus, a pressed command, the clipboard, the volume and a document's text |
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
| `MacWindowPage.swift` | `MacWindowPage`: the page a window shows, by its largest outermost web area: title and address as the walk met them and as they read again after the look, and the words selected in it, when the field that holds them has the keyboard in that window and is no secret one; `address`, an accessibility address as text |
| `MacWindowStanding.swift` | `MacWindowStanding`: where a window stands when it is looked at, read and never changed: in view, covered, minimized, hidden with its app, on another Space or off the screen for a reason macOS does not give, and whether its app keeps it out of pictures; its words say what an act would have to do to see it; `unread`, why an app that has windows offers none to read |
| `MacWorkContinuation.swift` | One request's bounded native takeover continuation |
| `TrustedRemoteEffectNodes.swift` | Provisioned SSH nodes retain bounded settlement evidence without claiming remote cancellation |
| `Turn+Mac.swift` | Per-turn Mac continuation, authority and operation context projection, the room the hand found (`MacRoom`) |
<!-- END GENERATED BLUEPRINT -->

#### MacIntegration

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacIntegration/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacIntegration/ -->
| File | Owns |
|---|---|
| `ConnectorActionContext.swift` | Resolved connector dispatch roots and sensitive data scope |
| `LocalConnectorActions.swift` | File and system handlers and the read-only subset offered as native actions |
| `MacContactsExecutor+Kinds.swift` | The contact every Contacts action answers with |
| `MacContactsExecutor.swift` | `CNContactStore`: checked Contacts reads and labeled mutations |
| `MacIntegrationPermissionStore.swift` | Checked consent, one kept value; complete supported axes; explicit OFF fences Full Mac |
| `MacIntegrationPermissions.swift` | Integration identity, consent values and mutation provenance; persisted integration IDs are stable |
| `MacLocationReader.swift` | Held fixes, bounded waits for CoreLocation replies, and the ask that waits for its answer |
| `MailCheckWords.swift` | What one Mail read established about reaching Mail, in words and with the next step |
| `MailMessage.swift` | A mail as every mail action answers and takes it, and the flat fields a saved place keeps of it |
| `MailReadLocator.swift` | `MailReadLocator` |
| `SystemPermissionPreflight+Pane.swift` | What System Settings has on screen, read only: its window, and with Accessibility the pane's title and its one list of apps with their switches; a list not wholly read is no list |
| `SystemPermissionPreflight.swift` | Observed OS grants and request admission for permission cards |
| `SystemPermissionSense.swift` | The one table of everything macOS must allow: each grant's name, what it lets the agent do (Info.plist's sentences are these words), its System Settings pane and its symbol, then the order they open in; the first sitting, the later card, Trust and the grants reading all read it |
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
| `ResearchFetchRecord+Paragraphs.swift` | One scan of an HTTP edition, with shared passages and coverage per question |
| `ResearchFetchRecord.swift` | Retained web read, extraction and coverage receipt |
| `ResearchHTMLExtraction+Page.swift` | Lay out source bytes and record only the ranges that may move |
| `ResearchHTMLExtraction.swift` | Scan decoded UTF-8 once, settling open elements into reading order |
| `ResearchHTTPResponse.swift` | Bounded research HTTP response and final URL evidence |
| `ResearchSearchResponse.swift` | Checked search envelope, result gaps and engine failures |
| `ResearchSearchResult.swift` | Checked search result and JSON projection |
| `ResearchTextDecoding.swift` | `ResearchTextDecoding`: strict response encoding |
| `SearXNGAutodetectResult.swift` | SearXNG discovery outcome, gaps and presentation |
| `SearXNGCandidate.swift` | Checked SearXNG setup candidate |
| `SearXNGStartError.swift` | Local SearXNG setup failure |
| `SystemDockerPSExecutor.swift` | Local Docker inventory, startup and SearXNG service setup |
| `URLSessionResearchHTTPClient.swift` | Bounded research HTTP downloads and cancellation |
| `WebSearchRoutes+Answers.swift` | What a web search and a web page read answer with |
| `WebSearchRoutes.swift` | `WebSearchRoutes`: checked SearXNG results, or the results page Chrome read where no SearXNG is set, and what would work on a Mac with neither |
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
| `MacAppIndex+Answers.swift` | `InstalledApps`: installed apps and current link and file handlers, two apps of one name told apart; `AppAnatomy`: what one app declares about itself |
| `MacAppIndex.swift` | Every app on the Mac, kept with its folders; an update reads only the bundles Spotlight names and the other copies of the same app; an app that carries an MCP switch or tool of its own says where when it is asked; first reads await gather, failure or shutdown |
| `MacAppSourceEvents.swift` | Descendant AX notifications and coalesced reads retain coverage gaps; bounded content-stall signals |
| `MacAppWindowText.swift` | `MacAppWindowText`: On-device window OCR; retain only redacted text/positions |
| `MacAttentionEvents.swift` | Passive input/scene events retain provenance; coalescing never delays synchronous takeover |
| `MacAttentionSnapshot.swift` | Bounded Mac attention session readout |
| `MacBackgroundSight.swift` | `MacBackgroundSight.resolve`: Exact identities precede partial names; preserve ambiguity and source failures; `names`: what an exact app name is; `choice`: ambiguous candidates by name and bundle id |
| `MacBodyNerve.swift` | Shared Mac workspace edges, foreground focus and intervention attribution |
| `MacControlChange.swift` | `MacControlChange`: what one press did, told from the readings an act already holds: whether it opened a place, the controls that appeared and closed, and each thing beyond opening that it did to the window, its file, its documents or the clipboard; a press whose after could not be read tells nothing and opened nothing |
| `MacControlMemory.swift` | `MacControlMemory`: the one store of what each app's controls did when pressed, one row a control over all versions, which an act writes as it settles and the first effect seen in a new version confirms or replaces, holding what the control last did apart from everything it ever did; a file that cannot be read is kept whole under its own name, said once, and learning starts again |
| `MacControlWays.swift` | One search from enabled controls and menu paths for exact and nearby names. Each hidden place keeps one predecessor, preferring a path entirely through openers. Only requested directions are unwound. |
| `MacDockItems.swift` | `MacDockItems`: the Dock's items, each known by its title and what it opens, read from the Dock's own list; a picture keeps the ones it showed, and an item it showed or a name is the live item it stands for |
| `MacDocumentRead+Passages.swift` | Versioned, redacted PDF pages, Word paragraphs and text lines shared by search, page reads and chat, with unread places and the next page |
| `MacDocumentRead.swift` | `MacDocumentRead`: Bounded extraction and accumulation, which keeps every PDF page in order, even without words; a frame knows whether its rows moved since the one before, and one that did not adds nothing twice |
| `MacDocumentReadTakeover.swift` | `MacDocumentReadTakeover.mark`: Physical takeover blocks later read-scroll emissions |
| `MacImageCapture+Provenance.swift` | Follow a pictured window without resizing. A click follows a pressable control by native identity, window, document, role, label, size and hit at the same offset outside rows. Check the point at each input and retain the window reading only for a proven button down, moved or stationary. A control renamed by an earlier step can keep its place by app identifier. A coordinate with no recognized control stays a coordinate |
| `MacImageCapture.swift` | Immutable captured image provenance and point targets, and the Dock's items a whole-screen picture showed; a picture of a window may hold the app's own pop-ups in front of it, and its targets belong to the window behind them. A pressable control's native reference stays in memory only |
| `MacImageFrames.swift` | Hold image geometry by image and session identity; a batch's held images resolve first; a point belongs to the app whose window the picture drew there, the desktop to Finder |
| `MacKnownControl.swift` | `MacKnownControl`: one control of an app, in the window it was seen in and with the app version it was last seen in, and what pressing it did: whether it opened a place, what appeared, what closed, what else it changed, by which route and when; only named controls with a lasting handle are kept, never rows, page content, document tabs, typed text or anything redacted |
| `MacLookCompileCaps.swift` | AX walk and perception compile bounds |
| `MacLookFrame.swift` | Retained percept, screen context and identity evidence |
| `MacLookFrameEntry.swift` | Retained AX control identity and redacted pre-action evidence |
| `MacLookFrameStore.swift` | Publish and resolve Mac look frames by source; a handle lasts as long as its frame is the latest, one that is only a place among several alike expires |
| `MacLookPercept.swift` | Immutable semantic percept, handle and readout vocabulary |
| `MacLookReadoutRecord.swift` | Retained screen readout identity and redacted text |
| `MacLookScope.swift` | Mac look scope and parser |
| `MacObservationMode.swift` | Interactive and passive Mac observation modes |
| `MacOwnWords.swift` | What tells look-alikes apart: for each member, the nearest text that only its own group holds, from the accessibility paths alone; handles bind it and choices say it |
| `MacPerceptionCompiler+Frames.swift` | Compile redacted snapshot text by AX path |
| `MacPerceptionCompiler.swift` | `MacPerceptionCompiler`: One AX snapshot supplies graded, redacted perception and stable target handles; its compile runs in stages over one `PerceptCompilation` |
| `MacPersonInput.swift` | `MacPersonInput`: when the user last touched this Mac, from the Mac's own clock and count of hardware input less what the agent posted on the screen, and presence from it; the input tap only hears a press that stops the hands; `observeReturn`, `observeTouch`, `pressed(since:)`, `NativeAgentMacEventIdentity`, `ScriptedInputSources` |
| `MacPointMark.swift` | `MacPointMark`: where the agent points, resolved by reads alone from a look's handle or image point, an item of the Dock as itself; what is no longer certain refuses |
| `MacPointerObservation.swift` | `MacPointerPosition`, `MacRegionAim`: Actual cursor and clear-region aim; unknown never invents origin |
| `MacPointerSight.swift` | `MacPointerSight`: what the user means by "What is this?": the words selected in the window under their pointer, else what stands under it with a picture of that spot holding that app's own windows alone and the pointer relative to the clipped bounds; NativeAgent's windows, excluded apps and secure input refuse; a secure field's value or selection, and one whose label can't be read, is never read; `selected`, the words selected in a window by its focused field or page, nil where that is not known; `window(of:)`, the title of the window an app has in front, nil where the user excluded that app |
| `MacScreenCaptureDisplaySelection.swift` | Select a display against logical capture bounds |
| `MacScreenCaptureSource.swift` | Mac screen capture scope, image and failure contracts |
| `MacScreenImageRenderer.swift` | Screen image renderer port and image-pixel marker placement |
| `MacScreenPageCompiler+PageCompilation.swift` | One compile's indexes and output across its stages: captions, editors, control folding, composite rows, sections and the reading-order render; a selection is shown only from a disclosed value |
| `MacScreenPageCompiler.swift` | Structural AX reading order, scoped alias folding, whole sentences, secret redaction and exact related actions |
| `MacScreenReadiness.swift` | Session readiness; event-judged automatic screen wake and caller-requested explicit settling |
| `MacScreenRender.swift` | `MacScreenText`, `MacScreenRender`: Shared semantic/pixel formatting retains compiler redaction |
| `MacScreenViewBuilder.swift` | View and mark construction from captured geometry and accessibility |
| `MacScreenViewGeometry.swift` | Translate between logical screen and captured pixel coordinates; one projection, which a drag's end takes whether or not it is inside the image |
| `MacScreenViewMark.swift` | Captured AX mark identity, geometry and redacted output |
| `MacScreenViewResultRedaction.swift` | Persisted result previews omit image payloads |
| `MacScreenViewSnapshot.swift` | View ID, time, scope, app/window, logical bounds and marks. FusedView reply owns text and pixel geometry. |
| `MacScreenViewStore.swift` | Publish and resolve the latest fused Mac screen view |
| `MacScreenViewTextRedaction+CaptionRuns.swift` | The one decision on boxes with text, for the accessibility tree and for OCR: a caption names the nearest run beside or right under it that reads as its secret, whole, and the empty field beside it |
| `MacScreenViewTextRedaction+Captions.swift` | What can be a caption in the accessibility tree, readable text, a field's own label or a group's title and never a file's name, and which nodes stand before it as values |
| `MacScreenViewTextRedaction+Masks.swift` | Inspect native AX fields and establish checked secret-mask coverage |
| `MacScreenViewTextRedaction+SecretShapes.swift` | Recognize opaque tokens, verification codes, cards and secret phrases |
| `MacScreenViewTextRedaction.swift` | Shared AX field, legend and label redaction decisions |
| `MacScreenWatch+Capture.swift` | `MacScreenWatch`: Exact capture with complete secret masks; inspect the newest pending frame even when static |
| `MacScreenWatch+FrameQueries.swift` | `MacScreenWatch.read`: Exact-frame pixel/text queries require current watch and secret verdicts |
| `MacScreenWatch+Hands.swift` | `MacScreenWatch.hand`: Watch-owned input through the watched window's seat, held from its first hand until the watch ends; per-event authority, exact-window and secret drag checks |
| `MacScreenWatch.swift` | Window watch capture, checked frame delivery and held-turn settlement |
| `MacVisualWindowRecord.swift` | Native window stacking, bounds and obstruction evidence, whether macOS shows the window now and whether its app lets it be pictured |
| `NativeScreenCapture.swift` | The main display at physical resolution for chat and lossless PNG bytes for both kinds of screen capture |
| `PDFPageScan.swift` | Uncovered picture regions read once at page detail, with embedded and recognized words compared in the same displayed coordinates |
| `PDFPictures.swift` | Painted PDF image bounds and source resolution in the displayed crop, following graphics state and nested forms |
| `PersonPresence.swift` | One Mac/phone presence; phone departure arms physical return, missing phone evidence stays unknown |
| `SystemMacScreenCaptureSource+Desktop.swift` | `captureDesktop`: the primary screen as the person sees it, taken once its windows hold still (at most 1.5 seconds), without NativeAgent's own windows; the controls of the windows in front that can be read meanwhile are recorded with it, so a point on it is checked as one on a window's picture is |
| `SystemMacScreenCaptureSource.swift` | Bounded ScreenCaptureKit capture and callback settlement; a window is pictured by its native number and never without one, each of its app's own pop-ups over it (lists, menus) is pictured the same way and laid on it, and none is cut at a screen's edge; a screen's records every window it shows but the system's own chrome; an area can be taken of one app's own windows alone (`capture(rect:of:)`); a window that could not be pictured says where it stands |
| `SystemMacVisualObstructionProbe.swift` | Window stacking, obstruction and hit evidence; a point on the menu bar or on a Dock item is on the system's own chrome, which the Dock, the window server and the window manager (Mission Control) draw |
<!-- END GENERATED BLUEPRINT -->

#### MacControl/Drivers

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacControl/Drivers/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacControl/Drivers/ -->
| File | Owns |
|---|---|
| `JointObserver.swift` | Foreground Accessibility subscription, refresh and run-loop shutdown |
| `MacAXActSource.swift` | AX targets retain stage, cause and remedy; window identity and URL evidence stay exact; the app's own front window being another one after an input is that input's answer, read one way for a press and for `MacWindowThing` |
| `MacAXAttributeRead.swift` | Checked AX reads wait for the app as long as the read has, a passive one a quarter second; they isolate node gaps, retain sibling evidence and share ordering; a title is drawn text even when the tooltip repeats it; an app's focused, main and listed windows are only the ones that stand |
| `MacAXEffectObservation.swift` | `MacAXEffectObserverSource`: Payload-free signals; bounded waits and lane-owned cleanup |
| `MacAXElementSource.swift` | Read-only AX contracts preserve gaps and observation-bound focus; `actingApp` is the app the act's seat is on, else the one the keys go to |
| `MacAXExecutionLane.swift` | Dedicated Accessibility execution thread, run loop and result crossing |
| `MacAXQuery.swift` | Passive, bounded part AX query over the shared strict walk and redacted legend |
| `MacAXRead.swift` | One AX read epoch with root, focus and observed window identity |
| `MacAXTargets.swift` | Own AX process wait targets and renderer readiness |
| `MacAXValues.swift` | AX identity, whether a window still holds the document it was seen with (`holds`: the same one, or the first file of one that had none, as it was saved here or under the name its title showed), geometry, bounded read evidence, shared window inventory and the one order that names an app's window: focused, main, first |
| `MacAccessibilityActuator.swift` | Requested AX mutation only; unsupported outcomes stop without substitution |
| `MacAccessibilityReader.swift` | MacAccessibilityReader strict bounded AX tree walk, traversal limits and cut evidence |
| `MacChromiumAccessibility.swift` | Renderer identity and activation; descendant events wake async content judging; synchronous reads never sleep |
| `MacDriverBinding.swift` | Mac driver binding, revocation, held input settlement, the processes its input was delivered to, and yielding to the person's input or waiting word |
| `MacInputEvents.swift` | One route per event: an act on an app's window is posted to that app through its seat, and only what the system itself receives goes out on the screen; per-event driver, target Write and person checks; the agent's pointer travels its reach first where the window shows, and on the screen route posts moves only inside the window it lands in; a scroll to a window is one pixel gesture of the lines asked; reading and held-input release remain available; a stopped gesture lets its held button go where it was pressed, so a stopped drag drops nothing; an arrow or function key carries the Fn and keypad flags a keyboard sends, so system shortcuts such as Mission Control answer |
| `MacInputRouting.swift` | Epoch-bound face input identity; posts once through the windows that stepped aside |
| `MacKeyFront.swift` | `MacKeyFront`: the app the keys go to, the workspace's front app or a system panel raised above the windows that holds the keyboard (Spotlight, an open menu-bar panel) |
| `MacKeyboard.swift` | `MacKeyModifiers`, `MacKeyChord`, `MacKeySyntax`, `MacKeyEvent`, `MacSecureEventInput`: Layout and secure-input rules |
| `MacLiveWindows.swift` | `MacLiveWindows`: whether a window stands, decided here alone and remembered for one operation or one seat: a dead element does not, nor a sheet or dialog the window that held it no longer lists, nor a window its app listed before and lists no more unless it is on another Space; what cannot be read keeps its last answer, and stands if it never had one; its reads end by the asker's deadline |
| `MacOpenMenus.swift` | `MacOpenMenus`: the menus one turn opened, by window number, each with the seat that keeps its app active while it is up; a menu that was open before the act is not in it, and the turn's settlement closes what is left |
| `MacPointer.swift` | `MacMouseEvent`, `MacScrollEvent`, `AgentPointerHold`: every pointer event carries its own point; where the hand last was; input-owned pointer holds restore the user's cursor; a hover keeps the cursor at its point through its dwell |
| `MacSeat+Show.swift` | `MacSeat.uncover`: a covered page's window, or a drop's window at its point, slides until about 2 points of it show, and is raised behind the front window only when no slide does it; only an act takes that step, a look asks `inView`, whether any of a window shows, and moves nothing |
| `MacSeat.swift` | `MacSeat`: one window of an app, known by its number, held for the act, the batch or the watch; taking it gets that window or throws with nothing left changed. It moves to another window only when the hand clicks that window, or when the agent's own step opened or closed one with no input from the user since. A window that no longer stands (`MacLiveWindows`) is answered to nobody and holds no keys. A pointer event goes to the app's window at the point, or to the panel service's twin of it; a key goes only while the app's key window is this one or a sheet on it. What it changes is recorded before it is written, and leaving puts it back |
| `MacWaitSignals.swift` | `MacWaitSignals`: Cancellable AX/app signal waits with owned observer lifetimes |
| `NSRunningApplication+Pid.swift` | The process that runs an app, found by its identity when macOS reports none for an app it relaunched |
| `SystemMacAXActSource+Closing.swift` | `SystemMacAXActSource`: the button that closes the sheet, dialog or popover around a control, known by what the system marks it as and never by its words: the cancel or close button, a file panel's by its identifier, else the button the agent named unless it aimed at the surface itself, else a default that stands alone |
| `SystemMacAXActSource+WindowActivation.swift` | `SystemMacAXActSource`: Window raise and activation observation off the AX lane |
| `SystemMacAXActSource.swift` | Scoped AX mutation handles, checked target resolution and native effect gates |
| `SystemMacAXElementSource+Attributes.swift` | Checked AX attributes, topology, masking and disclosure protection; an element that has no enabled attribute at all is enabled; a web area is read with its address |
| `SystemMacAXElementSource.swift` | AX element identities, application and window selection, and child traversal |
<!-- END GENERATED BLUEPRINT -->

#### MacControl/Effects

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacControl/Effects/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacControl/Effects/ -->
| File | Owns |
|---|---|
| `AppleScriptExecution.swift` | Native OSA: per-event target/Write checks, bounded replies, held calls and their settle, volume recipe |
| `MacActClosedLoop+EffectDifferences.swift` | `MacActClosedLoop`, `diff`: Redacted diff and target-owned press evidence |
| `MacActClosedLoop+EffectVerification.swift` | Compare intended effects and adjudicate checked action evidence; typed text that differs only in letter case arrived, recased by the app, and what was typed and what it reads are quoted, with where they part and their lengths, only for a field known to hold no secret; a change only observed (the focus, or the caret or value in it) is acted with verification not required, never verified |
| `MacActClosedLoop+SecureInput.swift` | Secure field and active secure-input refusals |
| `MacActClosedLoop.swift` | Closed-loop Mac read identity, focus gates, and wait evidence |
| `MacActReceiptRendering.swift` | `MacActReceiptRendering` enum; `actedReadout`, `actedElementJSON` |
| `MacActScrollDirection.swift` | Closed-loop Mac scroll direction vocabulary |
| `MacActSerial.swift` | `MacActSerial`: FIFO acts/watch hands; release held input on transfer and pass raced slots |
| `MacActVerb.swift` | Closed-loop Mac action verb vocabulary |
| `MacAppWord.swift` | Event-paced effect settlement that ends at the first held condition, at patience or, where a quiet is given, at one last reading once the app has notified and gone quiet, counted from the start of the wait at the earliest, the quiet asked again at each reading; off-lane app admission and payload-free mac.settled receipts |
| `MacApplications.swift` | Checked Mac application launch, activation, quit and installed app lookup |
| `MacChromeAnswer.swift` | `MacChromeAnswer`: what a click on the menu bar or the Dock brought, read from the screen's windows and the app in front: an app come forward, a window back on screen, a menu or panel opened or closed, Mission Control closed |
| `MacClipboard.swift` | Permission-bound pasteboard reads and writes, bounded redacted text and metadata-only copy observations |
| `MacCommandWindow.swift` | Which window a menu command would act on, read from the app itself just before it is pressed: its focused window, or its main window when it has none focused. It must be the window the act looked at, or that window's own sheet, still holding the same document (a new one saved for the first time under its own name is the same); an unreadable answer refuses, and an app with no focused or main window takes the command itself |
| `MacCrossAppDrag.swift` | A drag's destination words: what the named app holds, a password field on the way, and a point with no open ground |
| `MacFact.swift` | `MacFact`: one thing read of an app: there with its value, read and not there, or not read; only two that were both read can differ |
| `MacFilePanel.swift` | An open or save panel known by the identifier the system gives it, met by walking out from the target; its folder control says the folder's name (`place`) and its listing the address (`folder`, the parent of what it lists under that name), its file name only from its own name field and only as a readable leaf, and the pressed control is known as its commit button or an answer to a question it asks; its cancel button is known the same way |
| `MacGoToFolder.swift` | The named act that points an open or save panel at a folder: the panel is known by its own folder control before the shortcut is sent, the Go-to-folder sheet is event-ordered and its field focused, and the folder and file name are read back together (`MacFilePanel.swift`); typing never does this |
| `MacHandRepertoire.swift` | `MacHandRepertoire`: Bounded gestures, the pointer's minimum-jerk reach and drags, balanced holds and residual releases; a chord presses its modifier keys around its key, as a person does |
| `MacMenuBar.swift` | Scoped AX gaps; a reading's `incomplete` marks capped or failed reads apart from its depth scope; exact-branch press discovery retains siblings; normalized paths and choices share identity |
| `MacNotificationDelivery.swift` | `NotificationPostReceipt`, `NotificationPosting`: Acceptance evidence never proves observed delivery |
| `MacOwnWindows.swift` | `MacOwnWindows`: what the agent's own acts brought into being, each with the conversation it was made in: a window, held by window number through tab merges and title changes, is the agent's only when it appears in a process the act's input was delivered to, and when that process was launched during the act it came up with the app the agent opened, new or restored, unless it is the one new window of a `mac.go` whose requested document arrived; an app is the agent's when it was launched during an act that reached it; both are held until they are gone. `whose` says whose a window is, `standing` what of a conversation's is still there, with unsaved work marked; a window list that cannot be read never means gone |
| `MacRoom.swift` | `MacRoom`: the user's room as a turn's hand found it and leaves it, a turn part: the app and window in front and the pointer are noted when the hand is first used and before and after every act; a change is the agent's only when it came during an act, or from an app the agent opened, and the user pressed nothing, any other change becomes the room to keep and is not spoken of; at the end of a call that used the hand one line says what is different because of the agent (its apps still running, its windows still standing, unsaved work, what is in front, a moved pointer) or that nothing is, and the same line is not said twice in a turn |
| `MacSavedFile.swift` | One save, aimed before the press and judged the same on the menu, a button or the pointer: where it goes (a save panel's folder and name, or the document the window names), admitted by the policy file reads keep, and that file's identity before against after; a new sheet is waiting, and anything else is unproven with what is missing |
| `MacScroller.swift` | `MacScroller`: the one owner of a scroll's proof: the nearest area with a scroll bar on the asked axis, its position before, and whether it then moved the asked way, was already at that edge, stayed, or went the other way; every scroll route and the document read judge by it, and it puts a position back |
| `MacTextRestore.swift` | Retained text and target handle for closed-loop restoration |
| `MacTransientMenus.swift` | Bounded near-focus menu reads retain scoped AX gaps and structure without widening window capture |
| `MacTypedPassage.swift` | Where a run of typed keys belongs: after the words before the insertion and before the words after it, however far the app has caught up; the caret is read again before each further key, and leaving the passage stops the typing |
| `MacWindowThing+Differences.swift` | `MacWindowThing.differs`, `verdict`, `MacThingWatch`: the one judge of whether an act moved its thing: the names of what differs, how each is said in the user's terms (`said`: a window that came or went by its title and whose it was, the sheet that is up and on which window, unsaved changes, what a field reads now, what is selected, and of a field not known to hold no secret only that it changed, never its text, its length or how much of it is selected; apart from it what moved only inside the window), which differences prove the act and which are only observed (the clipboard, the focus, caret or value in it, a title or shape nobody asked of the window), and a window opened behind, which proves nothing; an app that came forward proves the act only when the user's presses can be heard and there was none since the reading before, and is only seen when they cannot; the watch reads the shape of the window whose title button was hit and reads the thing at each notification until the first difference, or for a gesture that selects text until the selection reaches as far as that gesture does, and its last reading comes once the app has gone quiet or patience ends |
| `MacWindowThing.swift` | `MacWindowThing`: what an act is about, read the same way before it, while it settles and after it, each fact there, not there or not read (`MacFact`): which app is in front and whether the act or the user can have brought it there, the app's version, whether it runs, how many windows and documents it has, each window by its number and title up to twenty-four, which of its windows is in front, the sheet that is up in it and on which window, that window's file, unsaved changes (the close button's mark or an "Edited" button within the title bar's height, and none only when that mark went from a window that names a file; otherwise not known), sheets, popovers, title, place and size, the focused element with how much is selected in it, how far that reaches, its caret, a digest of its value, whether it is known to hold no secret (`labelNamesNoSecret`) and only then its length and, when it is one short line of a text field, the value itself, and whether the selection is bold, and whether the clipboard changed |
| `OpenTarget.swift` | Open a URL through its explicitly named handler, a web address through Chrome on a Mac that has it, else the default handler, and retain its workspace receipt |
| `ProcessExecution.swift` | `ProcessExecution`, `ProcessRunResult`, `ProcessRunCancellation`, `ProcessRunIOFailure`: Process lifecycle |
<!-- END GENERATED BLUEPRINT -->

#### MacFourVerbs

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacFourVerbs/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacFourVerbs/ -->
| File | Owns |
|---|---|
| `MacFourVerbs+Act.swift` | `MacFourVerbs`, `act`, `actHoldingSerial`, `addAttention`: Deadline-bound named acts, repetition and effect receipts held under `holdingActSerial`; a batch holds every look and image its steps name before step one, a bare handle step the latest look, a resumed one the latest look of the window the flow recorded; a refusal after a changed world says when input already went out; the act held under the act serial is its own stage; a named act may read and act in one of the app's windows by its title |
| `MacFourVerbs+Batches.swift` | `MacFourVerbs`: Live ordered selections, complete step digests and stop settlement; a step may wait, briefly and within the act's time, until text is on the movement's one window and a wait step only waits; a wait not met, a window changed or a step left unconfirmed, kept ones included, stops the flow before the next step, and a step seen after its input is done and its own record settled, a failed settlement carried in the step's and the batch's result; the act's picture is of the moment the act ends, whatever ended it: the last step's own look, or one fresh look where something came after it; the look before a step aimed at an image takes one too, and an earlier picture never stands in for a later moment; a finished batch reports execution and effect apart, a stopped one counts what went out across its steps; a step says what the same act alone would (`came`), a stopped batch the verdict of the step it stopped at, and whether input went out stays apart from it, for what may be sent again; both name in words only the steps that did not land and say in `step_outcomes` what came of each step, in its own place |
| `MacFourVerbs+Choices.swift` | `MacFourVerbs`: the things one name fits, each told apart by the nearest text only its own row, section or caption holds, and named by its handle, which stays that thing when a list moves |
| `MacFourVerbs+ControlMemory.swift` | `MacFourVerbs`: a press is remembered once as it settles, from the last reading the act accepted, whether or not the act was stopped after it, and a control the pointer worked on last in this version is pressed by the pointer again; a walk uses the controls already read for it; a memory that cannot be read or written is said and never fails the act |
| `MacFourVerbs+CrossAppDrag.swift` | Settle a drag against two checked window anchors: another app's window, or another named window of the same app; a drop on a window lands on its open ground, never on an item in it, and where the user's windows leave it open when they do; the look after a drop into another app reads that app |
| `MacFourVerbs+Dock.swift` | `MacFourVerbs`: the Dock's items: one named, or pointed at in a picture that showed it, is pressed as itself, or a right click opens its menu; any other gesture there is refused before input |
| `MacFourVerbs+DocumentArrival.swift` | `MacFourVerbs`: whether a go's file or web address arrived in the app that received it: a file when the app's focused or main window names the same file by document or filename, a web address when the connected browser's active tab, read since the request, or else the window's AXDocument or AXURL equals it after scheme and host case and a trailing literal slash of the encoded path; a redirect or another address stays unresolved, never matched, and so does a file whose identity cannot be read; it is awaited while the app is still launching, its window is new during this go or the connected browser's tab has not answered, and unreadable only for an established window that exposes no address |
| `MacFourVerbs+LookCoverage.swift` | `MacFourVerbs.LookCoverage`: one coverage verdict per look; `partial` and `coverage` read the same gaps, and its words name an unreadable action name, state or label only when a control has it; there cut content, unreadable action names, attribute gaps that withhold a control's verbs, editor values, pixel text and a capped or failed menu read are missing and the remaining attribute gaps are metadata, in the detail alone |
| `MacFourVerbs+MenuCommands.swift` | `MacFourVerbs`: Menu/popup actions retain ambiguity, effect verification and read failures; `pressingMenu`: a menu command pressed on its own, held, watched and told as an act is; an app with no window is pressed the same way; `commandToPress`: a plain name the window was read not to have, that is exactly one command, by the same road, else `elsewhere` says where the menus have it |
| `MacFourVerbs+Navigation.swift` | `MacFourVerbs`: Launch Services recipient landing, named handler and foreground window evidence, an app or `.app` path bound to the process it opened, which has landed without a window when it has finished launching and its window list was read and is empty, with none on another Space; `openApplication`: go's application opening alone, for an act, always behind, verified landing or none; event-judged arrival, reading just the address while a document is pending, which also hears the app finish launching or quit; a file or web address lands only when its document arrives in the app that received it, its looks bound to that process, said apart from activation and the app's arrival, and an established window that exposes no address ends the wait at the first read |
| `MacFourVerbs+Observation.swift` | `MacFourVerbs`, `screen` (of a window named by its title when asked; it reads the window where it stands and moves nothing, and says first what `windowShown` says of it), `otherWindowsLine`, `ownWindowsLine` (the app's windows the agent opened and those whose origin is not known), `observedReply` (a drag of an identified element says how its frame moved), `visible`, `appBehindMe` |
| `MacFourVerbs+Outcome.swift` | `MacFourVerbsReply.came`, `Movement`, `answering`: what a Mac act came to, made in one place from what stands after it: `MacWindowThing` before the act against after it, the file a save wrote, up to three short texts that read differently now (a field's only when its label is known to name no secret), else what its own check saw, and never how the app's reply went; done when any of it was seen, not known when nothing was or when its own check could not prove it (`isUnproven`), whatever else in the window changed, which is told beside it, not done when it was refused or the thing asked for is not there; the sentence is the reply's first line and `came` in its detail, and a reply that made none says its own first line |
| `MacFourVerbs+OwnWindows.swift` | `MacFourVerbs`, `holdingActSerial`: an outermost act, named or by handle, runs under a bound driver and the act serial, and what it opened and moved is noted by the body (`MacOwnWindows`, `MacRoom`) |
| `MacFourVerbs+PerceptionSupport.swift` | `MacFourVerbs`: shared rendering/targeting `partition` and `supplementalDuplicateIndex` |
| `MacFourVerbs+PhysicalActions.swift` | `MacFourVerbs`: Shared name/image gestures retain focus and capture identity; an image point takes a scroll; a triple_click is three clicks at one point; an image point on the menu bar or a Mission Control thumbnail is admitted beside the window in front, even one Mission Control covers; a point the image's own window still shows (a floating panel over the document) lands there, a window named or not; a point on an item of the Dock is that item, pressed as itself (`MacFourVerbs+Dock.swift`); keys go on while the same window holds the focus and its document, wherever it moves or grows; a click on the menu bar goes when the app in front shows no window |
| `MacFourVerbs+Reaching.swift` | `MacFourVerbs`: `reach`: one reading of the app’s controls feeds both directions and an exact walk. Each opener must open again. The final act uses the control just seen and every end carries the receipts along the way |
| `MacFourVerbs+ScreenFusion.swift` | Call-local AX/pixel fusion binds window identity, targets and read gaps; empty looks grant no act window; `sight` runs in stages over one call's `SightState`, and publishes nothing of a window that left meanwhile: it sets that read aside and reads what stands, or says there is no window to see when the same one comes back; what a look records is recorded once its window has passed; its reading names the app's other titled windows and which of them the agent opened |
| `MacFourVerbs+ScreenPresentation.swift` | `MacFourVerbs`: supplemental AX native-page merge, `zoom`, `parseVerb`, `isRightClick` |
| `MacFourVerbs+ScreenWatch.swift` | Open a watch from the exact window admitted by sight |
| `MacFourVerbs+Seat.swift` | `MacFourVerbs`, `SeatExpectation`, `actOnApp`: an act on an app reads its window, takes that window's seat, acts and leaves it once; an act bound to the window a look read runs in that window or not at all; an act whose app is not open opens it behind through go's application opening and acts on the verified landing; front:true brings the app forward for the user first and leaves it there; `settlementDispatch` |
| `MacFourVerbs+SemanticAct.swift` | `actOnce`: admit, sight (`MacFourVerbs+SemanticResolution.swift`), a name the window does not answer exactly is reached out of view (`MacFourVerbs+Reaching.swift`), then pressed as the one menu command it is (`MacFourVerbs+MenuCommands.swift`), hit (`MacFourVerbs+SemanticHit.swift`); the Dock's items are named without a look |
| `MacFourVerbs+SemanticExecution.swift` | A proven image press takes the named press’s effect check and settlement. Shared semantic/physical execution; only a press verb presses a marked control, and focus never does; a marked control that drifted or could not be read is looked at fresh once before the act is refused, and a refusal says why |
| `MacFourVerbs+SemanticHit.swift` | `MacFourVerbs`: `actOnHit`, `hitRefusal`, `hitRoute`, `dispatchHit`, `hitFailed`, `hitLanded` (one resolved candidate: admission, pointer/wheel/supplemental/popup routes, the closed-loop dispatch with one same-window second look, and the receipt naming what was actually acted on); a named click on a thing with no press goes by hand, and a named open is a double-click by hand; an accessibility action sent but answered with an error is judged by the effect it was sent for, as any other, and a change elsewhere is said beside it; a type into a web page's field goes by real keystrokes; a press is remembered as it settles |
| `MacFourVerbs+SemanticResolution.swift` | `MacFourVerbs`: `typeWithoutTarget`, `sightAndResolve`, `noMatchReply`, `ambiguousReply` (a named act's sight: targetless typing at focus, the fresh read held to its window, name resolution with motion samples and bare fields; no match, which offers the nearest of the window, the control memory and the menus in one order, and ambiguity answer without acting, through `MacFourVerbs+Choices.swift`) |
| `MacFourVerbs+TargetResolution.swift` | `MacFourVerbs`: Exact names, ordinals and visible main-content scroll targets; a dismiss with no name, or aimed at a region, is aimed at the surface in front; nested matches of one name are one thing, the innermost; a press that still matches several controls asks among the controls alone; part of a name finds a thing for scroll, hover and move, and every other verb needs the whole name; `nearest` orders what is offered for a name by shared words, wherever it stands, and never chooses |
| `MacFourVerbs+Wait.swift` | One cancellable window wait for mac.wait, step until and plain after. Subscribe before reading, reconcile a new process and report the read that answered within the caller's deadline. |
| `MacFourVerbs+WindowShown.swift` | `MacFourVerbs.windowShown`: what a look says of the window itself above what it shows: the page's title and address, the words selected in it, whether the page changed while it was read or that this is not known, and where the window stands when it is not in view |
| `MacFourVerbs+WorkspaceControl.swift` | `MacFourVerbs`: One verb vocabulary and exact frame/handle admission with canonical effects; a plain text after is judged inside the act on the window it was admitted for (a handle's own look's window), on the first window the act brings, held by identity and waited for until the after's deadline, when the app had none, unread if that window is gone or no longer selected, and a met one shows the view that matched; a sight verdict settles its operation record before any expectation judges the reply |
| `MacFourVerbs.swift` | MacFourVerbs host, observation binding and four-verb contracts |
| `MacFourVerbsContracts.swift` | `MacFourVerbsSupplementalTarget`, `MacFourVerbsSupplement`, `MacFourVerbsSupplementalPerceptionSource`; four verbs dispatch through `MacControlClient`; permissionRemedy is the shared macOS grant remedy builder consumed by SystemPermissionPreflight and lower-level MacControl producers |
| `MacFourVerbsReply+Shown.swift` | `shown`: a Mac act's receipt as the agent reads it: what it came to stands in `came`, so its first line and the fields that judge the same thing are not said again; the receipt itself keeps them for the scripts that read them |
| `MacSightCaptureBinding.swift` | `MacSightCaptureBinding`: what one look holds from its first read to its last: the window from the moment it is picked, its page as the walk met it, the walk, the native targets, the masked picture, what it will record once its window has passed and whether they are all still current |
<!-- END GENERATED BLUEPRINT -->

#### MacPerception/Vision

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacPerception/Vision/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacPerception/Vision/ -->
| File | Owns |
|---|---|
| `MacVisionTextGeometry.swift` | `VisionRect`, `VisionSize`, `VisionTextBox`; shared image-pixel OCR geometry |
| `MacVisionTextRedaction.swift` | `VisionTextRedaction`, `VisionRedactedText`: Recognized text goes through the one caption decision with its own boxes; what overlaps a secret goes with it |
| `VisionColorRegionLayer.swift` | `VisionColorRegionResult`, `VisionPixelGrid`, `VisionColorRegionLayer` |
| `VisionFourVerbAdapter.swift` | `VisionPercept.fourVerbSupplement` and its stages `fourVerbRowRendering`, `fourVerbRowTarget`, `fourVerbSurface`, `fourVerbValues` over one `VisionSupplementState`: Additive physical evidence retains provenance and abstention |
| `VisionHandles.swift` | Quantized OCR text-region identity for vision handles |
| `VisionImageGeometry.swift` | Owned bitmaps and geometry-preserving crops; failed requested crops remain unavailable |
| `VisionPercept.swift` | `VisionAffordanceRow`, `VisionReadoutRow`, `VisionRecognizedText`, `VisionPercept` |
| `VisionPerceptionCompiler.swift` | `VisionPerceptionError`, `VisionRowDraft`, `VisionPerceptionCompiler` |
| `VisionPerceptionTypes.swift` | `VisionConfidence`, `VisionStateGuess`, `VisionEvidenceSource`, `VisionCandidate` |
| `VisionRoleGuess.swift` | Infer visual control roles and state from OCR and geometry |
| `VisionSaliencyLayer.swift` | `VisionSaliencyLayer`, `VisionKitSalienceProvider` |
| `VisionTextBandLayer.swift` | `VisionTextBandLayer` |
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
| `AnthropicConversation.swift` | Claude messages on the wire: each thought in its place while everything before it is unchanged, and the digest the next thought is bound to |
| `AnthropicMessagesWire+Decoding.swift` | Anthropic native and marker message stream consumption |
| `AnthropicMessagesWire.swift` | Anthropic Messages request and native or marker payload |
| `AnthropicOAuthTransport+RequestBody.swift` | `AnthropicOAuthTransport`, `ephemeralCacheControl`, `currentTurnUserIndex`; the previous-history marker on the last sealed exchange |
| `AnthropicOAuthTransport.swift` | Anthropic CLI headers, marker streams and credential storage |
| `AnthropicThinkingBlock.swift` | Signed and redacted Anthropic thinking blocks for replay |
| `AnthropicTransport+NativeTools.swift` | Anthropic native tool schemas, request encoding and stream preparation |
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
| `ChatGPTTransport.swift` | ChatGPT OAuth request/stream/error execution, zstd request bodies, with conversation or stable workshop-surface cache routing; `cachesOnlyWholeEarlierInputs`, the routes whose cache reuses only an earlier request's whole input |
| `ChatReasoningReplay.swift` | Chat Completions rows with each reply's own reasoning put back, required reasoning fields and the whole request a cache holds |
| `CodexExecutable.swift` | `CodexExecutable`: shared executable selection |
| `CompressedRequest.swift` | Send a request body as zstd on a route whose provider reads it |
| `ConversationPrefixTelemetrySink.swift` | Call-owned prefix measurement and tool weight publication |
| `ConversationPrefixTelemetrySnapshot.swift` | Conversation prefix measurements and the message digests Doctor compares |
| `ConversationWire.swift` | One turn's provider attempts and encoded pictures, shared by the rounds of a resident turn or standing helper |
| `DeepSeekTransport.swift` | DeepSeek API-key Chat Completions, model-bound thinking, required assistant reasoning fields and HTTP diagnostics |
| `GoogleTransport.swift` | `GoogleTransport`: Gemini API-key Chat Completions with tool-call signatures carried across tool loops |
| `HTTPProviderProfile.swift` | Provider HTTP profile, the form its requests are sent in, the bodyless and unsigned call that opens its connection before a request, and connection failure mapping |
| `HTTPStreamTransport.swift` | Shared provider HTTP request, bounded diagnostics, one resend without refused thoughts and stream settlement |
| `LLMCacheMarker.swift` | Provider prompt cache marker facts |
| `LLMCall+PrefixTelemetry.swift` | Call slots for prefix telemetry and Anthropic cache reuse |
| `LLMCall+SentCredential.swift` | Call-owned slot for credential evidence |
| `LLMCallTelemetry+SessionUsage.swift` | `SessionUsageReceipt`: what the provider counted for a conversation's last request, one per provider and model in the session's file with the newest on top; `routeUsage` gives a route's held place and density from every conversation that feeds the request, each with the session it came from |
| `LLMCallTelemetry.swift` | One trace per upstream attempt, with provider usage for spend and run accounting and opening against opening and subsequent attempts against their own turn (`firstDifference`), handed on as the route's session receipt when the call is a conversation's |
| `LLMClient+CodexAdapter.swift` | `CodexProcess`: one process lifecycle; strict UTF-8 pipes |
| `LLMError.swift` | Provider routing, credential and stream failures |
| `LLMMessageStreamEvent+Collection.swift` | Whole-reply collection, asked until it is answered, and stream settlement |
| `LLMMessagesStreamKind.swift` | Call-scoped message delivery kind |
| `LLMTransport.swift` | Checked provider transport contract: its connection opened ahead, its output allowance and its message stream |
| `LLMUsage.swift` | Provider usage parsing and streaming accumulation |
| `MoonshotTransport.swift` | `MoonshotTransport`: structured Chat Completions, vision/SSE and Kimi reasoning state across tool loops |
| `OpenAIExecutionControls.swift` | `OpenAIExecutionControls`: route-owned controls |
| `OpenAITransport.swift` | `OpenAITransport`: checked API transport and message encoding |
| `OpenRouterTransport.swift` | `OpenRouterTransport`: gateway-owned model transport |
| `OpenedConnections.swift` | `OpenedConnections`: which provider addresses have a connection opened ahead of a request, each opened once at a time and remembered only when it answered |
| `PlanUse+Account.swift` | A requested account reading, tied to the credential across the read, published in order alongside call receipts |
| `PlanUse+Balances.swift` | Account balances, grants and per-key limits kept separate from the cost of a call |
| `PlanUse+Limits.swift` | Named windows, extra usage, spend limits and reset grants from Codex and Claude account replies |
| `PlanUse+Observation.swift` | Private references to the dated fields of an account reading, compared only within the same sign-in |
| `PlanUse+Reading.swift` | Independent plan fields from API and subscription headers and Codex stream frames, and checked decimal amounts for provider receipts |
| `PlanUse+Words.swift` | One dated account reading in Providers, Diagnostics and the owner's turn, separating observed credit use from availability |
| `PlanUse.swift` | Dated allowance evidence bound to the sending account, folded by field across direct reads and call receipts, visible only for the current sign-in |
| `ProviderErrorBodyDrain.swift` | Error diagnostics settled by body EOF, read error, byte cap or cancellation |
| `ProviderFailure+Refusal.swift` | What the provider says blocked the request and whether a time names a reset or a requested pause, independent of retry policy |
| `ProviderFailure.swift` | Typed provider diagnostics, failure classification and work evidence |
| `ProviderHTTP.swift` | Shared provider sessions, request headers, transport errors and retry timing |
| `ProviderLLMClient+Assembly.swift` | Resident provider assembly and explicit alternate-root refusal |
| `ProviderLLMClient.swift` | Checked provider request admission, dispatch and lifecycle receipts; a request waits here behind its account's hold and is asked again when it ends |
| `ProviderOutputDiagnostics.swift` | Redacted provider-output diagnostics and checked retention |
| `ProviderReplyWork.swift` | ProviderReplyWork and its LLMCall slot own transport cancellation and draining |
| `ProviderStreamGuard.swift` | Provider attempt lifetime, every sign of life as movement, output accounting and the next ask of an unanswered request |
| `ProviderStreamGuardConfig.swift` | Validates provider timeout settings from the environment for dream preview and delegation |
| `ProviderStreamInput.swift` | Provider message request input and call context |
| `ProviderWire+JSON.swift` | Checked provider JSON and shared tool-result encoding |
| `ProviderWire.swift` | Provider HTTP byte transfer, request receipts and response lifetime |
| `ProviderWireCodec.swift` | Streaming wire codec, provider events and reply stream |
| `ReasoningThread.swift` | Running digest of everything a request says before a thought, computed the same way when a thought is received and when it is sent back |
| `ResponsesWire.swift` | Responses request and stream decoder binding |
| `SentConversation.swift` | `SentConversation`: the request a whole-request cache holds, sent back as the start of the next one |
| `SentCredential.swift` | Fingerprint evidence for the credential actually sent on a call |
| `WireBody.swift` | Encode the sorted request once. Compare settings, system, tools and item digests without cache marks in memory and record the first difference |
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
| `CloudPhraseSpeaker.swift` | OpenAI's voice saying one phrase at a time on this Mac: each phrase asked for whole within the provider's limit, the next ones asked for while one plays, and a phrase silenced part way kept so it can be said again |
| `MicrophoneFloor.swift` | Who holds the Mac microphone: one recording at a time, and the newest press takes it from the one before |
| `MultimodalTTS.swift` | `MultimodalTTSError`, `SwiftOpenAITTSClient` |
| `ReadingVoice.swift` | Which of the Mac's voices says a sentence: the user's own when it speaks the sentence's language, else the best one installed for that language; words too few to tell stay in the voice before them |
| `SwiftOpenAITTSClient+ChatVoice.swift` | Cloud speech synthesis bound to Chat's provider |
| `VoiceOutputController.swift` | One reading at a time in the voice the user's settings choose, whole or as its answer grows, a sentence at a time (`TalkPlayback`): silent while the microphone is open, taken up again after a press without words, ended at once by words, Stop or Quiet, and told to who asked when it was heard to its end |
| `VoiceOutputModeSelection.swift` | The read-aloud route Trust allows |
| `VoicePreference.swift` | Stored quiet choice, and the Mac's own voice and the cloud voice as separate selections, parted once from the name they shared by the saved route and the voices installed |
<!-- END GENERATED BLUEPRINT -->

#### ModelCatalogs

Directory: `Modules/NativeAgentCore/Sources/ProviderRouting/ModelCatalogs/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/ProviderRouting/ModelCatalogs/ -->
| File | Owns |
|---|---|
| `ChatGPTAccountModelRefresh.swift` | `ChatGPTAccountModelRefresh`: account discovery outside dispatch; says when it cannot ask |
| `CodexAccountModelCatalog.swift` | One account-checked model list for Codex and ChatGPT, with its availability and version notice |
| `FirstPartyModelCatalog.swift` | `FirstPartyModelCatalog`: shipped floor rows, route contracts, effective lookups and one output allowance |
| `FirstPartyModelDiscovery+Contracts.swift` | Exact first-party model descriptors, date normalization and sibling rules |
| `FirstPartyModelDiscovery+DeepSeek.swift` | DeepSeek's live model capabilities, shipped limits for ID-only lists and Flash alias resolution |
| `FirstPartyModelDiscovery+Fetching.swift` | First-party model endpoint requests, checked decoding and offered-list ordering |
| `FirstPartyModelDiscovery.swift` | Freshness for account model lists and credential-bound first-party catalog decoding |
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
| `HeldNote.swift` | `HeldNote`: the one line a turn that waited a minute or more is told, how long and for what; sent with the request that goes on and kept in its conversation once answered |
| `LLMCall+Asker.swift` | `LLMCall.asker`: who a held call belongs to (the run, whether the user asked it, since when if a restart cut it) and how its turn's present account and model are read |
| `LLMProviderStatusFeed.swift` | checked, credential-bound observation |
| `LLMToolSchema+WireEncoding.swift` | Checked provider tool schema parameters |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for ProviderRouting diagnostics |
| `Provider.swift` | Saved provider record and checked coding |
| `ProviderCatalogSnapshot+ProbeModel.swift` | Choose an available model from a checked probe catalog |
| `ProviderCatalogSnapshot.swift` | Checked provider account catalog and offered models |
| `ProviderGroupWriteFailure.swift` | Provider group write failure and projection state |
| `ProviderGroupWriteResult.swift` | Committed provider group write receipt |
| `ProviderHold.swift` | `ProviderHold`: the reason an account is waiting, which models it covers, when it is asked again and the one line said meanwhile; `Moved` when the choice changed while a turn waited |
| `ProviderHolds.swift` | `ProviderHolds`: the one owner of what each account waits on, saved in `llm/provider_holds.json`; every model call passes here, waits without calling while its account is held, and goes on when the time comes, the account, model or sign-in changes, or an answer ends the hold; one ask knocks for all, the user's first |
| `ProviderModelChoice.swift` | Model and effort checks. Tiers use `ProviderRouter.requireAdmittedRoute` |
| `ProviderReasoningSelection.swift` | Preserves an explicit effort or the row's declared default; capability admission belongs to routing |
| `ProviderRecovery.swift` | A request the provider did not answer is asked again, paced, until it is answered or its caller stops it; one an account said no to is asked again behind its hold |
| `ProviderRecoveryPolicy.swift` | `ProviderRecoveryPolicy`: typed failure classification and descriptions |
| `ProviderRegistry.swift` | Built-in provider connectability, transport profiles and root-bound adapter construction |
| `ProviderRouter+Admission.swift` | Checked turn admission through the provider routing owner, and whether the mind has anything to think with now: an account, a model, and neither held |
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
| `MessageAttribution+Speaker.swift` | Read an admitted speaker for observation, recall and memory without changing steering |
| `PeerDataTaint.swift` | Peer provenance, steering, task elevation and the caller trust rule |
| `PersonsWords.swift` | What the user said in this turn, joined messages included, and when they last said something in it |
| `PreApprovalToolValidating.swift` | Preapproval argument checks and card reason disclosure |
| `PureToolArgumentValidating.swift` | Execution-parser preflight port without I/O |
| `ReplyChoices.swift` | The things a turn shows with its reply, in the order shown across its nested calls: each once, two versions or two pieces with the same bytes staying two, with how much of the reply was written before it and its shape, measured then; the reply being written is told the whole list of what stands each time it changes, one change after another |
| `ToolDispatchClient.swift` | Tool dispatch, admitted execution and offered tool catalogs |
| `ToolDispatchRecord.swift` | Pre-execution call identity, result and whether an intact bot check was returned |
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
| `CognitiveRuntimeProviding.swift` | Runtime port for attention, prepared cognition and turn presentation; a step is observed beside the turn, in order |
| `CognitiveSubstrate+Ingest.swift` | `CognitiveSubstrate`: `ingest`, `ingestResident`, `reconsolidateCompletion` |
| `CognitiveSubstrate+InnerState.swift` | `CognitiveSubstrate.innerStateReading`: bounded mind/body introspection |
| `CognitiveSubstrate+Maintenance.swift` | `CognitiveSubstrate`: microcycle settlement, maintenance deadlines and emotional consolidation |
| `CognitiveSubstrate+MindLedger.swift` | `CognitiveSubstrate`: bounded suppressions and disposition undo |
| `CognitiveSubstrate+Research.swift` | `CognitiveSubstrate`: workspace intervention and frozen Observatory reads |
| `CognitiveSubstrate+Session.swift` | Session identity normalization for cognitive records |
| `CognitiveSubstrate+StudioEvents.swift` | Studio journal event, felt as the agent feels while writing it, its ingestion and cognitive delivery bus |
| `CognitiveSubstrate+Values.swift` | `CognitiveSubstrate`: the marks the app's own machinery leaves in saved text, stable ids and saved values read back |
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
| `OrganismFrozenRead.swift` | Frozen body read with its held observation time, one reference to all who hold it |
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
| `ContextArena.swift` | `ContextArena`: generations with their mind table, leases, pressure and post-lock health invalidations |
| `ContextAssociationGraph.swift` | Generation-held memory associations, masked transitions and per-seed PageRank |
| `ContextAtomDraft.swift` | Draft context atom shape, embeddings, the passages of a text longer than the model sees, source provenance, and the hash of everything a draft says |
| `ContextAtomID.swift` | Canonical context atom identifier and stable source and atom digests |
| `ContextCandidateScore.swift` | Context eligibility decisions and candidate scoring values with their existing codecs |
| `ContextClient.swift` | `ContextClient`: current feature-surface lookup with one typed query and bounded results |
| `ContextCompiledSource.swift` | Compiled descriptor, content hash and atoms. See `ContextStoredSource` for source health |
| `ContextCorrectionScope.swift` | `ContextCorrectionScope`: each atom's occasion worked out once, the turn's scope it is met against and the standing agreements a scope admits, never authority |
| `ContextExpander.swift` | `ContextExpander.expand`: offered-pointer expansion without mutation or authority |
| `ContextFeedbackEvent.swift` | One saved word of feedback on chosen context: used or corrected, when, and on what evidence |
| `ContextFeedbackState.swift` | `ContextFeedbackState`: what use has taught of each atom, taking events in the order they happened, however late they are saved: utility, activation, decay and reachability. Only an atom an event names is reduced, and only again when its own events change; a memory use requires a judgment, other atoms count deliberate expansion |
| `ContextFlowStoreError.swift` | Context store pruning receipt and checked storage failures |
| `ContextFreshness.swift` | Time bounds and freshness of context atoms |
| `ContextGenerationDraft.swift` | Context generation draft and committed generation record |
| `ContextHealthEvents.swift` | Root-owned context health invalidations; readers subscribe before reading and release on cancellation |
| `ContextInjectionPolicy.swift` | Context privacy, injection policy, content roles and `ContextSourceRange` UTF-8 range validation |
| `ContextMemoryLead.swift` | `ContextMemoryLead`: rendered age at the turn's pinned instant, roots and source |
| `ContextMindTable.swift` | `ContextMindTable`: one row number to a memory; its facts worked out once, each word, name and act pointing at its rows; a word says less the more rows, and the words those were drawn from, hold it; made with a generation and patched where a memory changed |
| `ContextPacket.swift` | Context packet, expandable pointers, safe representation leads, the matched passage of a long memory, the memory an item is close to and retained memory roots |
| `ContextPersonaSourceNaming.swift` | Canonical persona document and scoped memory record locators |
| `ContextPreparation+Feedback.swift` | saves each word of feedback, a judged turn's uses at that turn's time and only on words unchanged since, hands it to the state it teaches, and reads that state for the generation in use |
| `ContextPreparation+SourceReconciliation.swift` | source compilation, checked faults and gated generation publication; a change that comes while the published generation is reopened waits for it |
| `ContextPreparation+TurnSelection.swift` | turn leases, authorization, precoverage and verified delivery |
| `ContextPreparation.swift` | Context lifecycle, health invalidation, publication admission and shutdown drain |
| `ContextPreparedTurn+CameToMind.swift` | Prepared turn ambient recall: what a step's words touch is weighed over the mind table and checked in one read; standing agreements the moment meets first, then memory that stands out above what the turn already holds, never what the turn already holds or has read nor a second moment of a care it holds; disclosed items and degradation |
| `ContextPreparedTurn+MetAct.swift` | The one standing agreement, or the one lesson about an act, nearest to what the agent wrote in a call it is about to make or that did not go through: measured among all it knows without ranking a packet, past the best that chance gives among them, and never one that is already in front of the agent. |
| `ContextPreparedTurn.swift` | Prepared context lease, packet, feedback, what the turn deliberately read, and expansion budget |
| `ContextProjectionSources.swift` | `ContextCompiledProjectionProvider`: derived sources, what each owner's were made from, those owed another reading, exclusions and checked publication |
| `ContextQueryEmbeddingTicket.swift` | Turn query embedding request, waiter and publication ticket |
| `ContextQueryReadings.swift` | `ContextQueryReadings`: what was asked, as vectors: the message's passages and the user's own words, equal among themselves, and apart from them the readings with the names written in |
| `ContextSQLiteStore+Codecs.swift` | Context row codecs and retained embeddings; a damaged vector is said and left to be made again |
| `ContextSQLiteStore+Maintenance.swift` | `ContextSQLiteStore`: feedback, health, pruning and vacuum |
| `ContextSQLiteStore+Schema.swift` | checked current Context schema, fresh creation and the stamps of what each owner's sources were made from |
| `ContextSQLiteStore.swift` | `ContextSQLiteStore`: derived generations; canonical sources remain truth |
| `ContextSelectionConfiguration.swift` | Context selector limits, ranking weights and named admission errors |
| `ContextSelectionReceipt.swift` | Selection degraded sources, budget and explicit current receipt evidence |
| `ContextSelectionRun.swift` | One selection in progress over the mind table: what may be shown, what the question's words and vectors touched, and what was picked, held by row |
| `ContextSelector+Associations.swift` | Verified indirect context pointers and their selection receipt |
| `ContextSelector+Closeness.swift` | Which chosen memories stand close to each other, and the item a memory takes: its whole body, the passage that matched, or a short telling under the one it is close to |
| `ContextSelector+Eligibility.swift` | Shared context admission predicates for selection and expansion; with no moment given, what stands whatever the hour |
| `ContextSelector+Relevance.swift` | The question's words and vectors met against the mind table's rows, and the score each row takes from them; among a crowd nearness is read against the crowd and never against a fixed mark; a long memory stands by its best passage, less the chance its number of passages gives |
| `ContextSelector.swift` | Deterministic direct context packet selection over the mind table, the same weighing for what comes to mind mid-turn, and receipt assembly; among a crowd a memory comes when its words, or an ask it has served, stand out past the best that chance gives or by three deviations, whichever is less, and otherwise its place stays empty; a weaker incidental match passed over on a related ask leaves its place empty |
| `ContextSourceDescriptor.swift` | Context source descriptors and entity contracts |
| `ContextSourceID.swift` | Canonical context source identifier |
| `ContextStoredGeneration.swift` | Immutable stored generation, source and atom rows and their indexes |
| `ContextSurface.swift` | Context surface, source and atom kinds and authority ordering |
| `ContextTurnPreparing.swift` | Turn context preparation port and checked failure |
| `ContextTurnRequest.swift` | Admitted context with its original message, optional recall subject, semantic query and the memories that asks like this one stood on or passed over |
| `ContextVectorIndex.swift` | The mind table's vectors, one matrix to a model and width, each vector under its memory's row number |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for Context diagnostics |
| `NeedSignal+CameToMind.swift` | Moment query projection preserving held turn authorization and coverage |
| `NeedSignal.swift` | Context need, admitted origin/authorization, cache identity vocabulary |
| `RequiredDocumentMirror.swift` | Required documents, ordering, coverage and mirror validation |
| `ShownRecall.swift` | What a turn was shown by recall or an exact read, each memory or lived moment with the revision of its words then; the ones a judgment was asked about; and which of them the reply stood on |
| `StablePromptKernel.swift` | Stable prompt kernel identity, included documents, surface guidance and fingerprint |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/ -->
| File | Owns |
|---|---|
| `MemoryBringBack.swift` | `MemoryBringBack`: an old store's memories come back through the agent's own write, each rooted in its recorded provenance |
| `MemoryDataProvenance.swift` | `MemoryWriteContext` builds roots from tellings, attested tellers and whose words the turn had read; `MemoryDataProvenance` reads steering and presents each root as a `MemoryRootLine` |
| `MemoryDueDateStamp.swift` | `MemoryDueDateStamp`: what marks a memory as a plan: its short words, what would end it, who has the move, and the day or instant it names, if any, with the end of that day |
| `MemoryEnding.swift` | A memory that is over: `valid_to` has passed, `ended` in its metadata says who said so, in which words and where, and what came in that ended it; its own words never change, it competes for no place, asked recall still finds it, and a restore takes the ending back. A plan that something broke says so the same way under `broke` and stands |
| `MemoryKindStamp.swift` | `MemoryKindStamp`, `writerKinds`, `personKinds`: shared kind vocabulary and conservative defaults |
| `MemoryLifecycle.swift` | Canonical lifecycle and recall exclusion rules |
| `MemoryMoments.swift` | `MemoryMoments`: moment-row classification and recall origin |
| `MemoryPatch+DoorUpdate.swift` | Decodes memory door update fields into a canonical patch |
| `MemoryPatch.swift` | Canonical memory mutation fields and metadata merge |
| `MemoryPolicyGate.swift` | `MemoryPolicyGate`: checked saved memory authority |
| `MemoryRecord.swift` | Durable memory record and lossless unknown-field codec |
| `MemoryRecordDisclosure.swift` | `MemoryRecordDisclosurePolicy`: record privacy independent of tool admission |
| `MemoryReplacement.swift` | What a memory is now: `StoredMemory.isHeld`, the one answer to whether the agent goes by it; the two metadata keys that name what replaced it, read in one place; and where that chain ends (held, past, or really gone) |
| `MemorySenseProvenance.swift` | `MemorySenseProvenance`, `MemoryStorage.markVersionWrong`: warnings and sense-version metadata |
| `MemoryStatusModels.swift` | MemoryV2 counts, embedding and after-turn recovery (the journal's owed turns) wire models |
| `MemoryStatusProjection.swift` | `MemoryV2NativeStackSnapshot`: memory and embedding health, recent misses |
| `MemoryStore+AdaptivePromoter.swift` | Recovers the canonical memory promoter for a data root |
| `MemoryStore+EmbeddingRuntime.swift` | Memory-owned backend convergence and action-index updates |
| `MemoryStore+MeaningSearch.swift` | The installed embedder reads questions and batches source passages in one model epoch |
| `MemoryStore+Proposals.swift` | `MemoryStore`: `propose`, `acceptProposal`, `supersedingAcceptance` |
| `MemoryStore+Recall.swift` | `MemoryStore`, `recordRecallHits`, `recall`, `readMemoryRecord`: recall continued after the last memory shown, each page filled with rechecked hits, and delivered-hit credit |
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
| `SelfInMind.swift` | `SelfInMind`: the parts of itself the agent holds in mind, their blocks (`TextPassages`) and their reconciliation |
| `UserPicture+Pins.swift` | Standing fact eligibility and source attribution |
<!-- END GENERATED BLUEPRINT -->

#### Onboarding

Directory: `Modules/NativeAgentCore/Sources/MindCore/Onboarding/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/Onboarding/ -->
| File | Owns |
|---|---|
| `Birth.swift` | `Birth`: the first line of the agent's life, written once as setup commits, and the names its hello goes by |
| `OnboardingClient+Completion.swift` | The completion intent: the self is born in mind, the profile written and the birth recorded before the sentinel, then the intent clears |
| `OnboardingClient+Identity.swift` | Checked identity, whether a USER held in mind was authored, and the shared manifest/byte writer |
| `OnboardingClient+ProfileRepair.swift` | Missing-only profile repair under completion and profile locks; completed persona bytes stay intact |
| `OnboardingClient+Reset.swift` | Durable reset intent and recovery: the self leaves mind into its history, the window's last picture goes, then completion evidence is removed |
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
| `CognitiveSubstrate+ConversationalAppraisal.swift` | `CognitiveSubstrate`: what a read message did to the feeling, whose words they were, the words that name what a text is about, and completions |
| `CognitiveSubstrate+Mood.swift` | `CognitiveSubstrate` mood: read-time emotional-tag integration, disposition, congruence, felt-day summaries |
| `CognitiveSubstrate+SemanticAppraisal.swift` | `SemanticAppraisal`: meaning, care stakes and grounded belief reactions |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate/Attention

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Attention/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Attention/ -->
| File | Owns |
|---|---|
| `CognitiveAttentionSignals.swift` | Attention cues, candidate scores and token budgets |
| `CognitiveSubstrate+Attention.swift` | Checked care identity, atomic worth landing, drive claims and returns |
| `CognitiveSubstrate+AttentionSignals.swift` | Bounded resident attention and removal of forgotten memory nodes and cooldowns |
| `CognitiveSubstrate+Hearing.swift` | One comparison of a happening's whole content, passage by passage, with the cares, for the agent's own wondering, and with everything open, to pick the few worth asking about; what the answer touched of the agent's own is settled on its care |
| `CognitiveSubstrate+RemindedOf.swift` | A felt care and the request's verified readings meet at one exchange, with a single repeat key and room for both signs |
| `Counted.swift` | `Counted`: one open thing someone is counting on, read from its owner (a plan of the user's, a step that waits for news, a question or a stance of the agent's own): its words, what would end it, who has the move, by when and since when |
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
| `CognitiveCare+Folded.swift` | `CognitiveCare.Folded`: older movements kept as counts, days, net and total movement and the charge still left in them |
| `CognitiveCare+Questions.swift` | `CognitiveCare.Question`: every open question under its own id, with when it was asked and last considered and the words the agent wrote for asking it outside; asking joins, only the same words are the same question |
| `CognitiveCare.swift` | Care stance, relationships, depth and bounded story; open questions with when each was asked, durable merge links |
| `CognitiveCareJudgment.swift` | Decodes checked care judgments and grounds them in presented cares |
| `CognitiveCareLine.swift` | Presented care, its open questions in the order shown and exact judgment identity |
| `CognitiveCareMigration.swift` | Persisted care seed and import marker fields |
| `CognitiveCareMove.swift` | One movement the agent makes in a care of its own, and why one was not made |
| `CognitiveCareNotSaved.swift` | Care persistence failure and affected identities |
| `CognitiveCareProvenance.swift` | Trusted care speaker evidence and normalized principal keys |
| `CognitiveSubstrate+CareMove.swift` | `CognitiveSubstrate`: the agent moves a care of its own: asks, answers, folds or rests a question, closes one and asks the next, changes stance, or lets the care go with its story kept; the same call again returns the care as it stands |
| `CognitiveSubstrate+CareNightAnswers.swift` | `CareNightAnswer`: how a night's care lines name the open questions it was shown and what its answers do to them |
| `CognitiveSubstrate+CareNightLedger.swift` | `CareNightSettlement`: which dream's judgments the cares already hold, saved with those cares in one write and kept until that dream's journal is done |
| `CognitiveSubstrate+Cares.swift` | Presented cares, embedding sources, provenance-gated care judgments and durable merges; a settled change is published only once it is saved, and made again on a care that moved meanwhile; a movement of the agent's own is worked out aside and held once it is saved |
| `CognitiveSubstrate+CaresEstablishment.swift` | Establishes initial cares, the one for the user with the questions the agent is born wanting answered, and imports retired standing-view and thought-seed rows |
| `CognitiveSubstrate+CaresMind.swift` | Care pressure, vector reuse by source and epoch, the stories attention and recall read and eligible cares and their touches for the agent's hour |
| `CognitiveSubstrate+CaresNight.swift` | `CognitiveSubstrate`: checked nightly care/self settlement and pure previews |
| `CognitiveSubstrate+CaresSettlement.swift` | Shared stance and complete-link merge transformations; a merge keeps every question still open |
| `CognitiveSubstrate+CaresTouch.swift` | `CognitiveSubstrate`: the agent's own open questions, quiet ones too, touched passage by passage by what it hears and reads, and one settling of what touched them |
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
| `CognitiveSQLiteStore+Reads.swift` | `CognitiveSQLiteStore`: `loadRestoreBundle`, `loadArtifact`, `loadReceiptRecords` |
| `CognitiveSQLiteStore.swift` | `CognitiveSQLiteStore`, `backupForDoctor`, `commitMaintenance`: checked storage |
| `CognitiveSubstrate+Persistence.swift` | `persistAffectAndNodes`, shared affect checkpoint with memory cooldowns and the stages not yet saved |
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
| `CognitiveReflectionReceipt+Payload.swift` | Checked reflection receipt payload codec; a receipt saved without a `view` field takes its stance from the `view:` lines its reflection holds |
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
| `CoreMLEmbeddingProvider.swift` | Loads checked Core ML assets, keeps the model's digest across launches while its files are unchanged, and serves corpus and query embeddings |
| `EmbeddingError.swift` | Checked embedding setup, loading and inference errors |
| `EmbeddingModelDownload.swift` | `EmbeddingModelDownload`: checked resumable installation and convergence |
| `EmbeddingProvider.swift` | Corpus and query embedding port: one usable vector for every text, or the model's own failure, and the passages a memory or a question longer than the model sees is read in |
| `EmbeddingRuntimeSnapshot.swift` | Serving embedding backend, availability and generation snapshot |
| `ManagedEmbeddingProvider.swift` | Serving backend selection, one shared activation probe per load and notification after verified attachment |
| `MemoryEmbeddingEpoch.swift` | vector-space identity, vectors with their epoch and owned convergence |
| `MemoryEmbeddingEpochState.swift` | Embedding corpus rows, staged vectors and activation state |
| `MockEmbeddingProvider.swift` | Explicit deterministic mock embeddings and unit normalization |
| `WordPieceTokenizer.swift` | `WordPieceTokenizer`: bge BERT vocabulary tokenization, greedy subwords, encoded token IDs and the passages a text longer than the model sees is read in |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2/Interpretation

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Interpretation/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Interpretation/ -->
| File | Owns |
|---|---|
| `AdaptiveMemoryPromoter+Interpretation.swift` | Interpret each checked moment, giving way while a user is waiting, with eligible pins, corrections and recall |
| `AdaptiveMemoryPromoter+PartSettlement.swift` | Settle the accepted parts of a saved judgment and the use of what was recalled through their effect owners |
| `AdaptiveMemoryPromoter+Promises.swift` | `AdaptiveMemoryPromoter`: which turns are moments and of what share, turn-owned completed acts, promise matching, evidence-backed closure and the way of being the agent undertakes held in its self |
| `AdaptiveMemoryPromoter+Recovery.swift` | `AdaptiveMemoryPromoter`: event-owned owed-turn recovery with recorded provenance |
| `AdaptiveMemoryPromoter+Staging.swift` | Stage checked memory decisions and settle superseded proposals |
| `AdaptiveMemoryPromoter.swift` | Admit owed turns, checking conversation kind only when it can change their share |
| `AdaptiveMemoryValues.swift` | Adaptive candidates, extraction evidence, observation and shared hygiene vocabulary |
| `AfterTurnInterpretation.swift` | Saved after-turn judgments, which recalled memories the reply stood on, and the sections still owed |
| `AfterTurnMemoryFailure.swift` | Checked after-turn interpretation and storage failure |
| `MemoryCandidateQuality.swift` | `MemoryCandidateQuality`: an empty text and the app's own printed labels are no memory |
| `MemoryManagerAct+Found.swift` | Whether a turn's acts found something out: something it wrote down, sent or made that names a page or a file the same turn read outside the agent's own records |
| `MemoryManagerAct+Proof.swift` | What a turn's acts changed, made and looked at, by what each says it did (`ActDid`; what looked, kept the agent's own record, did not say or left only scratch the work's words don't name is never making), which of it the work's words promised, whether completed checks saw every promised thing after its last change, which is all that settles a proof still owed, and what a turn that calls aimed work met has seen of it: what it made itself and whether it opened that after, a chosen version that is gone, an output nobody looked at as it stands |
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
| `KnowledgeGraphIndexer+EntityExtraction.swift` | Names grounded in a fact, the profile and contacts, and the system’s joined names in the language of the memory |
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
| `KnowledgeGraphStore.swift` | Canonical graph candidate ranking, a word weighed by how few entities hold it, entity search and name matching |
| `KnowledgeGraphTypedRead.swift` | Typed checked projections on `KnowledgeGraphReader` |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2/Recall

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Recall/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Recall/ -->
| File | Owns |
|---|---|
| `MemoryPersonNames.swift` | One person's spellings grounded in a message or a checked fact, and their shared weight in recall |
| `MemoryRecallHit.swift` | Recall result with score, preview and retained fields |
| `MemoryRecallQueryExpansion.swift` | `MemoryRecallQueryExpansion`: persona/user name-aware first-person recall rewrites |
| `MemoryRecallScoring.swift` | `MemoryRecallScoring`: the words of a memory and how much each says, which is less the more often the memories and the words they were drawn from hold it; lexical weight, decay and explicit kinds |
| `MemoryRecaller.swift` | Disclosure-aware recall projection and delivered-hit credit |
| `RecallWalk.swift` | `RecallCursor`, `RecallWalk`: one ranking read into places from the last memory shown, memories close to a place's first following it in their own words |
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
| `MemoryStorage+Comparison.swift` | `MemoryStorage`: the key two texts share when their words are the same, and disclosure scope |
| `MemoryStorage+ContextReading.swift` | `MemoryContextReading`: the memories context is made from, all of them or those changed since a revision, read in one snapshot with the revision they are true of |
| `MemoryStorage+Corrections.swift` | `MemoryStorage`, `correctionMoments`: idempotent canonical correction occurrences; reviewed agreements and challenged results |
| `MemoryStorage+Curation.swift` | Paged memory curation, standing candidates, filtering and status counts |
| `MemoryStorage+Current.swift` | What a current memory is: one awaiting admission or superseded keeps its row, history and links and isn't one |
| `MemoryStorage+DreamLessons.swift` | The memory each lesson of an unfinished dream lives in, its own row or the one it folded into, written with it and kept until that dream's journal is done; what it replaced, and every lesson ever written with the line it came from |
| `MemoryStorage+Dreams.swift` | Dreams held in mind: each dream a row, published with the night's boundary and how far it read the memories in one transaction, rested in place, and the earlier diary's one Arrival |
| `MemoryStorage+EmbeddingEpoch.swift` | `MemoryStorage`: atomic corpus activation and the action index |
| `MemoryStorage+Integrity.swift` | `MemoryStorage`, `requireSemanticIntegrity`, `spotlightSnapshot`, `createConsistentBackup` |
| `MemoryStorage+Migrations.swift` | `MemoryStorage.migrator`; registered GRDB schema migrations |
| `MemoryStorage+OwedVectors.swift` | Queries missing vectors and settles late landings and refusals; a damaged saved vector is said and owed again |
| `MemoryStorage+Passages.swift` | `MemoryPassage`, `MemoryStorage`: the expected passage count and split rule on the memory, and passage vectors owed, landed and read under the memory's own id and epoch |
| `MemoryStorage+Plans.swift` | `MemoryPlan`: what someone said they will do or are counting on, each with its words, what would end it, who has the move, its day or time if it has one, who said it, when and where, and what broke or ended it; the ones still standing, and the ones something ended on a day |
| `MemoryStorage+Presentation.swift` | Transactional adoption, settlement, publication and retirement of optional presentation choices |
| `MemoryStorage+Projections.swift` | Page regions, Today moments, projection hooks and ordered pin reads for the user picture |
| `MemoryStorage+Proposals.swift` | `MemoryStorage`: `repairSupersededProposals`, `stagePendingProposal` |
| `MemoryStorage+Reading.swift` | What one memory touches and how it was corrected: its graph neighbours, its recorded correction occurrences, the proposals waiting to replace it, the memories it replaced and where its own replacements end, and the note of a correction the user sent about it |
| `MemoryStorage+Recall.swift` | `MemoryStorage`: the recall snapshot, ranking by a memory's best passage in one score-then-id order, and the canonical recheck of what is delivered |
| `MemoryStorage+Searchable.swift` | `MemorySearchable`: everything the user can look through (kept memories, waiting and let-go proposals, learned choices) as identifiers, folded words, dates and pins, held until a commit touches what the Memories page reads; its revision is of what it holds, and a part that could not be read is named and read again next time |
| `MemoryStorage+SelfInMind.swift` | The self held in mind: its rows, the one change as one transaction, and the earlier form's documents arriving once |
| `MemoryStorage+Tombstones.swift` | `MemoryStorage`: forget by both fingerprints across saved copies, close rejections and owed vectors |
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
| `AgentContactEntry.swift` | The agent every contact action answers and takes: who it is, how it stands, what it can do and, in detail, how it is reached |
| `AgentContactIdentity.swift` | Read checked peer identities and exact display names |
| `AgentConversationApproval.swift` | Approved contact replay through the initiating exchange and ordinary gates. |
| `AgentConversationContinuation+BotResults.swift` | Validate a requested helper run and its delivered result against the same address for conversation, attention and workspace |
| `AgentConversationContinuation.swift` | Queued send resumption, delayed contact replies and retained reply delivery. |
| `AgentConversationDelivery.swift` | What settles a contact send's obligations, and exact contact acceptance evidence |
| `AgentConversationExchange+Lifecycle.swift` | `AgentConversationExchange`: `started`, `absorb`, `timing` |
| `AgentConversationExchange+Words.swift` | Where an exchange's words are: in its own row while it is open, then in the transcript row it names, once that row is seen to say the same; words no transcript has stay in the row |
| `AgentConversationExchange.swift` | One contact exchange: what was sent, what came back, each by its words or by the transcript row that holds them, and its delivery evidence |
| `AgentConversationLive.swift` | What a contact is doing with a message while it is open, held in memory and shown as it moves; its first sign of life is saved on the conversation it belongs to |
| `AgentConversationNotice.swift` | Carry a contact notice into its continuation |
| `AgentConversationQueued.swift` | Queued send, delivery holds and saved turn restrictions. |
| `AgentConversationRecord+PeerHealth.swift` | Peer-health projection from recorded exchange and receipt evidence. |
| `AgentConversationRecord.swift` | Retain conversation and send evidence |
| `AgentConversationRouting.swift` | `AgentConversationRouting` enum; `route`, `wrap` |
| `AgentConversationRunning.swift` | Process-local contact sends, reply watches and settlement handoff. |
| `AgentConversationSentRow.swift` | The place and whole-text digest of the row one send wrote, which its reply is matched to. |
| `AgentConversationSession+ApprovalReplay.swift` | Exact approved exchange lookup and replay with retained turn steering. |
| `AgentConversationSession+Followups.swift` | Queued sends keep the initiating live turn; restart checks each saved continuation. |
| `AgentConversationSession+Presentation.swift` | Canonical receipt interpretation and one exact exchange read as its contact's story |
| `AgentConversationSession+Send.swift` | Admit and dispatch contact sends on the initiating turn and transport. |
| `AgentConversationSession+Settlement.swift` | Retained contact send outcomes, the default wait a contact's record sets, inline wait and authored reply settlement. |
| `AgentConversationSession+Waiting.swift` | Checked waits and restart reads settle sends from retained handles or their restart cause. |
| `AgentConversationSession.swift` | Contact admission, single-conversation limits and receipts from the route used for dispatch |
| `AgentConversationStop.swift` | Retain the state and time of a stopped contact send |
| `AgentConversationStore+Persistence.swift` | One row per conversation and one per exchange (`RowStore`), each written only when it changed and all of a save in one transaction; the rows as they stand held once per state of the file; a conversation let go stays as a row marked gone; what waited in another life of the data folder is stopped once, at launch |
| `AgentConversationStore+Release.swift` | Project changed conversations and open sends, a send on record with nothing open left as it is, send what waited for the Mac once it is free, and let settled words go to the transcript |
| `AgentConversationStore+Replies.swift` | Locked replies, ordered pickup, inline delivery and exact acceptance receipts for changed sends |
| `AgentConversationStore+TakeOver.swift` | The rows made once, whole or not at all, from the four files the conversations, those let go, the live view and the read marks stood in; every word is taken as it was, and the files stay as they were |
| `AgentConversationStore+Words.swift` | Settled exchanges leave their words to the transcript: a reply no line holds yet is written first, a row is named only where it is seen to say the same, and named words are read back from it; at launch the same pass finishes what a stop cut short |
| `AgentConversationStore.swift` | Retained conversation identity, send evidence and ordered admission of sends and reports to a caller. |
| `AgentConversationView+MessageFacts.swift` | Read exact exchange, queued and held delivery evidence independently of answer state |
| `AgentConversationView+Worklog.swift` | Read dated leads and whole entries by exact time from the worklog a contact's own recipe names |
| `AgentConversationView.swift` | Retained send evidence, live progress, queues and conversation presentation. |
| `AgentConversationWatches.swift` | Begin and end process-local tracking for background sends. |
| `AgentMessageFiles.swift` | Admit outgoing files before sending. |
| `AgentMessageStanding+Evidence.swift` | Finds a sent message by its own or its exchange's identity and reads its standing from that exchange's record, or from what its transcript row kept once the record let it go |
| `AgentMessageStanding.swift` | What is known of one message sent to a contact: whether it left, whether the contact acknowledged it and whether an answer can still come, and the one wording of it every face shows |
| `AgentPeerHTTP+Conversation.swift` | Conversation transport callbacks retain task handles before forwarding live progress. |
| `AgentTableRead.swift` | A contact's observed Desk and Table reads or mutations. |
| `AgentThread.swift` | What reading, messaging and stopping an agent answer: the conversation's exchanges, one send's receipt and reply, a stop, and a contact's own reply landing |
| `AskedWait.swift` | `AskedWait`: how long a call asked to wait, taken as the longest there is when it asked for more, which its answer says in `wait_detail` |
| `ContactAddressBook.swift` | ContactListFacade owns checked address-book doors and their LatestRead publication |
| `ContactConversationReads+Lines.swift` | One contact's or helper's messages in the order they were written, each of mine with the standing of its own exchange: the newest ones, and back to each message still out, a page of them for a contact whose thread is looked at, or all of them once it is read further back |
| `ContactConversationReads+Phone.swift` | The phone's agents list from each contact's newest messages, the newest page of one contact's thread read alone |
| `ContactConversationReads.swift` | Contact history read one contact at a time, one unbroken page of the newest for a contact whose thread is looked at, all of it once that thread is read further back, and the last of it for the others, a contact whose sources are as they were keeping the lines already read, each message with its standing and one line for a message the user sent again; a conversation that cannot be read makes only its own contact say so; live flights |
| `ContactReadings.swift` | Gives each contact's summary and thread one rising revision: the same sources keep theirs, a later reading of changed sources takes a higher one, and a reading overtaken by another is read again |
| `ContactReplyReads.swift` | Which replies a contact has fetched and how much of each, one row for each run beside the conversations, found by its session |
| `ContactReturns.swift` | Returned contact news, published once: news already in the record is a yes. |
| `ContactStory.swift` | One contact's conversation told as a session's story is: each message beside what came of it, whoever began it, newest first, and one of them whole by its cursor; each names its conversation and everyone whose words or steering are in it, and is trusted only when all of them are; a named conversation is read alone |
| `ContactThread+Projection.swift` | Project contact threads from their conversations as they stand, a line without a readable time kept in its written place, each view a run showed carried by that run's own last words, or by the message that started it while it has none, never by another run's; the newest lines read back only as far as the sends asked for, or as one unbroken page of them that no unread file could add to; and dispatch typed contact entries |
| `ContactThreadReadouts.swift` | Root-scoped contact and independent helper watches: an act is read for only when it names a contact or is a helper's run, a saved conversation only when it is a contact's, its newest page only while someone looks at that contact's thread, and all of it once they read further back; checked in-memory publication feeds the Helpers face |
| `HeldSend.swift` | Held send records, scoped work reads, unanswered questions, withdrawals and delivery of exact answers |
| `HeldSends+Passing.swift` | When a held question that reached its contact is passed over: the one it was asked of has ended for good or is no longer a contact, which is looked at first, or a message sent after it was answered and no piece of work waits on it |
| `HeldSends+Silence.swift` | Offer each unanswered send to the agent once: a recent one by itself, older ones together by contact. |
| `HelperContact.swift` |  |
| `MessageFacts.swift` | Project acceptance, reach and read evidence for an exact message. |
| `NativeAgentEngine+ContactCommands.swift` | User-initiated sends, atomic held-message replacement and original-scope Stop |
| `NativeAgentEngine+ContactEntries.swift` | Bind contact writes to the engine and data root |
| `Turn+Agents.swift` | `Turn` parts agent conversations own: the user's own send and a user-approved host act |
| `UserInitiatedSend.swift` | Exact user-requested contact send matching and one-shot consumption. |
| `WorklogRead.swift` | A contact's own worklog as it is read: dated leads, or one entry whole in the shape its writer gave it |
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
| `AgentWorkspaceNavigation.swift` | `AgentWorkspaceNavigation`, `Session`: Resident item context, arrivals and door page |
| `AgentWorkspaceReadiness.swift` | Per-call permission evidence and named owner action filtering |
| `AgentWorkspaceSavedReply.swift` | `AgentWorkspaceSavedReply` struct; `title`, `evidence` |
| `AgentWorkspaceScreenPreview.swift` | Read-only home and current room previews |
| `AgentWorkspaceWork.swift` | `AgentWorkspaceWork`: Desk reads, existing app edits and owner continuations |
| `AgentWorld+Consequence.swift` | What a thought changed: per invocation of its turn, every distinct handle a folded act with an occurred effect changed, else the outermost standing receipt |
| `AgentWorld.swift` | Hold retained world evidence, freshness and source failures |
| `BodyQueue.swift` | `BodyQueue`, `BodyFinding`, `file`, `resolve`: stable finding identities |
| `ChatWorkspaceBinding.swift` | Bind workspace reads to the originating turn |
| `ChromePageMirror.swift` | Retain mirrored Chrome tabs, whether a tab is still open only to be read (`openToRead`, `claimToClose`: any use of it in between keeps it), and resolve exact page rows |
| `FamiliarLines.swift` | `FamiliarLines`, `mind/familiar.bin`: first encounters alone prime recall; met keys are appended, a later key wins, and the file is rewritten at twice its size, when old keys are let go or after an unfinished append |
| `HumanConversationIndex.swift` | bounded human index; unavailable source/revision never invents provenance |
| `HumanConversationRead.swift` | Project checked user conversation evidence |
| `MacRoomBody.swift` | Turn-free body readings for Home and the Mac room, and the window observed by a Mac verb |
| `MacScreenPreviewBus.swift` | Shared masked screen previews, capture geometry and bounded read text; source replacement clears stale content. |
| `MyQueueReady.swift` | Match steps to a turn before checking full Desk readiness, project due times, delivery identity and full task ranges |
| `StepSights.swift` | What one step showed the user, for its saved row: each screen preview published to the user while it ran, a file on disk, a picture it opened, and the pictures and files it made |
| `SurfaceLayoutLive.swift` | Observe and publish live layout snapshots through LatestRead |
| `SurfaceLayoutStore+Answers.swift` | What `layout.read` and `layout.write` answer |
| `SurfaceLayoutStore.swift` | Read, check and write versioned surface layout snapshots |
| `ToolSignature.swift` | `call`, `doorArgs`: checked argument shapes |
| `Turn+Workspace.swift` | `Turn` part the workspace owns: the turn's screen-preview sink |
| `UntrustedText.swift` | Neutralize action-like markup in room text |
| `WorkContextQuery.swift` | `WorkContextQuery`: a topic's words, each weighing what it says: less the more of what was ever said holds it; what a text shares with them |
| `WorkConversation.swift` | A piece of work's own conversation: its identity, its opening on the one exchange that asked for it, and who its answer is owed to |
| `WorkInHand.swift` | The one piece of work the agent is in the middle of and where it stands, read from the Desk and never written |
| `WorkRound+Left.swift` | What a round of an own thing got further by, read from its acts and never from what was said: a hand that went through for the first time, something it wrote down that names what it read outside the agent's own records, or something made |
| `WorkRound+Look.swift` | Which kind of round of aimed work opens and the words it opens on: a fresh look, given only the aim, what it is compared against and what there is, with the call that opens each thing, what the user said of it and the tries kept unshown; a round that makes, which goes on from what the look found; or one a result came back to |
| `WorkRound+Stopped.swift` | What the user's Stop did to a piece of work, told by the owners of each part: what ended since, what is still ending and not confirmed, and what had already left, which a Stop never calls back |
| `WorkRound.swift` | How a round of a piece of work ended, read from its own acts: it made something, or what came back to it has not been looked at yet, it was a fresh look, what it set going is still running, or it landed nothing, with the outputs it promised and what it looked at; and what a turn that closes aimed work says it has seen of it, in its answer and on the Desk row: what it made itself and whether it opened that after, and what nobody has opened as it stands |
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
| `AgentContactRoutes+MCP.swift` | Authenticated MCP transport and retained contact message responses; a session that calls is told to where the agents' sessions stand. |
| `AgentContactRoutes+Replies.swift` | Retained reply projection, HTTP and SSE delivery and exact reply-fetch accounting. |
| `AgentContactRoutes+Table.swift` | Checked contact Table reads and scoped writes with recorded evidence. |
| `AgentContactRoutes.swift` | Authenticated contact routing, shared HTTP wait and retained task admission. |
| `AgentContactRuntime.swift` | Contact worker execution, current authority and reply or repair settlement. |
| `AgentContactSSE.swift` | A2A event-stream framing, delivery acknowledgement and subscription settlement. |
| `AgentContactTaskCallbacks.swift` | Durable callbacks, each with its own last failure on its task's row, and the pickup at launch of what was accepted before a restart, one task at a time |
| `AgentContactTaskReceipts.swift` | A contact's message and the task it became, two rows of `Asked` written at once, so one message has one task; a task's reply goes when its time is over and its outcome stays |
| `AgentContactTaskValues.swift` | Contact task records, worker inputs and results, event parts, reply recovery and job artifacts. |
| `AgentContactTaskWire.swift` | A2A wire projection of retained task and stream facts |
| `AgentContactTasks+Bridge.swift` | Builder ingress shares retained task admission. |
| `AgentContactTasks+BridgeLifecycle.swift` | Ordered bridge activation, approval and receipt observation, and worker refresh. |
| `AgentContactTasks+Replies.swift` | Retained caller results, canonical task reply recovery and exact fetch accounting. |
| `AgentContactTasks.swift` | Contact task ownership, replay admission, workers (a restarted turn is a task's worker only when it is that task's own run; any other runs on in its own conversation), subscriptions and terminal settlement. |
| `AgentContacts.swift` | Engine-owned contact tasks and execution across peer doors and continuations. |
| `Asked+TakeOver.swift` | The table made once, whole or not at all, from the five places these records stood in, before anything reads it; a record that does not read stands as an unreadable row that names its old place and is never done again, and the old places stay as they were |
| `Asked.swift` | `Asked`: requests in either direction, one row for each door and key: who asked what (`digest`), how it stands, whether it is still open, and the answer. A claim is one insert that does nothing when the row stands; an answer goes by the row's own age, when the table is written to, and the row stays |
| `ClaudeBridgeMessageRuntime.swift` | Claude bridge reply waits and settlement through accepted turn exit. |
| `ClaudeBridgeRuntime+Debug.swift` | Authenticated organism debug routes using the listener's existing request claim and response latch |
| `ClaudeBridgeRuntime+Operations.swift` | Bridge admission records the direct tool request as the origin of its acts and preserves steering through settlement |
| `ClaudeBridgeRuntime.swift` | Retain accepted work until exit; connections own passive reads. |
| `ClaudeBridgeStateProjection.swift` | Bridge state; recent notes read ForPerson's in-memory inbox and retain read failures |
| `EngineAgentBridgeCompletionSender.swift` | Deliver bridge completion to local chat, connectors and the phone |
| `HumanConversationReplyService.swift` | `HumanConversationReplies.reply` |
| `NativeAgentA2AWire+Parts.swift` | A2A content validation, and an answer's parts in the order it has them: a shown file stands after its paragraph whatever structured copy goes with the answer, a file stays a file, and the text parts joined by a newline are the answer's exact words; file byte ceiling comes from Shared's `ChatAttachmentTypeResolver` |
| `NativeAgentA2AWire+Push.swift` | `AgentContactCallback`, `AgentContactPushConfig` |
| `NativeAgentA2AWire+REST.swift` | `AgentContactA2AEndpoint.handleREST` |
| `NativeAgentA2AWire.swift` | A2A HTTP bindings use contact task workers; turns execute through shared chat |
| `NativeAgentMCPWire.swift` | MCP negotiation, parsing, caller-supplied request identity and reply projection |
| `ReplyCompletionLedger+Delivery.swift` | Retained reply delivery reconciliation, artifact acceptance and terminal receipts. |
| `ReplyCompletionLedger+Kept.swift` | A reply's row in `Asked`: how it stands, whether it is still open, a former life's shown as stopped, and what is owed for it written to its experience; and what every door together says of a run's delivery |
| `ReplyCompletionLedger+Locations.swift` | The doors replies are kept under for Claude, contacts and the user. |
| `ReplyCompletionLedger.swift` | What becomes of each reply, kept in `Asked` under one door: digest claims, saved answers, uncertain outcomes, stops and recovery from the transcript |
| `ReplyReceipt.swift` | Read delivery standing, destination and origin without loading answers. A former life's outstanding reply is stopped. |
| `TranscriptOrigins.swift` | Which agent started each run, read from a conversation's transcript and only onward from what was read before |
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
| `AppToolExecutor+AppDoor.swift` | Resolve mounted visible input and route admitted calls, deeds, actions and undo replay, an undo's ending written on the change it took back before it runs and as it ends (`UndoEndings`) |
| `AppToolExecutor+Attach.swift` | What a reply or a message carries: a Make piece as itself or as the file others open, at the version the work here chose unless another is named, a picture the agent was shown, the verified originals of one sheet, or a file inside the Trust fence, copied once as it is admitted; one of the agent's own files goes on the Make shelf as it is shown, as the next version of the piece named or of the one made before at that path, with the files it came from; what could not be kept as asked is refused, never sent as a plain file, and what the file names that could not go with it is named |
| `AppToolExecutor+BatchApproval.swift` | Group eligible calls on one card |
| `AppToolExecutor+Browser.swift` | Browser calls and transient preview |
| `AppToolExecutor+BrowserReads.swift` | Fresh and sense-backed page reads |
| `AppToolExecutor+BrowserSetup.swift` | Chrome status and platform runner |
| `AppToolExecutor+CardVerbs.swift` | Match bound app arguments to handler input and delegate to `PermissionLaw.personDecided` |
| `AppToolExecutor+ChromeControl.swift` | Checked Chrome control and motor receipts |
| `AppToolExecutor+ChromeFieldBatch.swift` | `runChromeFieldsCall`; one form held from its first field to its send, which `pressChrome` sends |
| `AppToolExecutor+ChromeFields.swift` | `AppToolExecutor`, `resolveChromeTarget`, `chromeFields`; the row an act names, the fields a call asks for |
| `AppToolExecutor+ChromeFollowed.swift` | `openChromeLink`, `chromeFollowed`, `chromeSeenAfter`, `chromeClickNote`; what followed a click or a key, and the page a link opens in another tab |
| `AppToolExecutor+ChromeHandOver.swift` | `chrome.hand_over`: the tab goes to the user, one card asks them, and the errand waits on that card |
| `AppToolExecutor+ChromePress.swift` | `pressChrome`, the one place a page is pressed: under Full Mac it goes; otherwise it goes where the page itself shows that nothing leaves it, and what else it sets off is judged there, asked about with its terms (`PagePress`), and held to them after the yes. A press whose end was not seen shows the page before it goes again |
| `AppToolExecutor+ChromeReadback.swift` | The rows after a refused press, the page a wait hands back and scrolled windows joined by element |
| `AppToolExecutor+ChromeSearch.swift` | Read the windows of one Chrome results document while its tab is held |
| `AppToolExecutor+ComposerActions.swift` | Read and act on a held composer, show a made piece at a version or its newest, answered by what the window shows, and show, set and close the agent's panes (a dry show drawing one admitted face at each requested width, a show of a design the turn holds answering what it draws differently, `AppToolExecutor+HeldDesign`), one given no place going into the conversation, an address alone (`of` with no view) or place:"card" resting as its line in the card (`paneGiven`), a place or size remembered only as the window accepted it, for the showing that asked |
| `AppToolExecutor+DoorBatch.swift` | Apply step-by-step admission, ordered effects, Stop and settlement |
| `AppToolExecutor+DoorPages.swift` | Resolve the current sidebar page, page and item lookup, access and versions |
| `AppToolExecutor+DoorReading.swift` | Direct home engine entry, page/item/find reads and call-fit census |
| `AppToolExecutor+DoorScript.swift` | Run gated scripts, give a script that threw the values it had read, and withhold handles superseded by new steering sources |
| `AppToolExecutor+DoorUndo.swift` | Resolve an undo by its step, admit the owner's inverse and settle its original row from readback |
| `AppToolExecutor+Evidence.swift` | Bind selected held reads to one Make version and compare each with a new read through the calling turn's door |
| `AppToolExecutor+FoldedActions.swift` | Folded execution and preflight; a named ability action's answer is its run's `returned` with the run's receipt (`partRunReceipt`) laid over it |
| `AppToolExecutor+HeldDesign.swift` | A fixed face's keyed blocks as sections, doubled letters in table row fields, and the designs a turn holds without showing them (`HeldDesigns`, one turn part `TurnDispatchClosure.withTurn` makes for its own turn id and clears when that turn settles; the newest eight, each by a short name): one a dry pane.show drew, and a fixed face a pane.show refused as bad_face, each with the title, face or code, reads, keys, until, glass and reset that call gave and never a read's answer; pane.show {tried} puts the named one under what the call gives, and {repair: {at, value}} or a list of them (at a path as a fault names it, value null removing a key or item that is there) mends its fixed face, or the newest held for that pane when none is named, both at the door, before the script credential check, then through the ordinary show; a repair that cannot reach its path changes nothing held, a mended face refused again is held in its place, and a design that draws lets that pane's refused one go; and what a shown design draws differently from when it was tried (`differing`) |
| `AppToolExecutor+HomeArrive.swift` | One world happening from the admitted caller |
| `AppToolExecutor+InteractionCards.swift` | Card admission, actions and grant settlement |
| `AppToolExecutor+InteractionReceipts.swift` | Shared interaction failures and results |
| `AppToolExecutor+ListCoverage.swift` | Whether an answer reads on past what it carries, which markers belong to one list, whether a deed is final, and an action's one-per-value argument |
| `AppToolExecutor+Make.swift` | `AppToolExecutor`; Make's reads (with what the user said of a piece), finds, adds (with the files a version came from and what was said to have changed), removals and exports, each held to the version this turn stands on, a pane kept as a piece, and the changes to one part of a piece |
| `AppToolExecutor+MemoryActions.swift` | Memory owner and checked rewrite actions |
| `AppToolExecutor+MindAnswers.swift` | What `mind.*` answers: one run of a mind owner and what each look found, the agent's body, misses, and `ThreadEntry`, a care of the agent's own |
| `AppToolExecutor+MyQueue.swift` | `runMyQueue`; Exact-id intentions, watch reporting, schedules, habits and closure receipts, with the version a step chose marked on its piece in Make |
| `AppToolExecutor+Notifications.swift` | Notification and chat post effects and receipts; a post's file stands after its words and goes with them to every door |
| `AppToolExecutor+PagePresentation.swift` | Present held pages and their read evidence |
| `AppToolExecutor+PaneLook.swift` | pane.look: the agent's own pane (or kept page, or a pane pane.show only tried) drawn by the window process apart from every window and handed to the turn as an image the way a look's pixels are, with its words, how much of its whole height was drawn (next draws the part below, of the same drawing at the same width, `PaneLooks`), the surface (its conversation, the HUD or the Work pane) and width it was drawn at and, for a live pane, the window's one presentation of it (the same a show and a room answer with), else whether the user has it on screen; a closed pane a show brings back is not drawn, and the answer says how to bring it back; no window, no drawing |
| `AppToolExecutor+PaneRead.swift` | pane.read: the pane's declaration as a value (what pane.show last accepted, with its revision; whether that revision drew or broke, with the cause and where to mend it; a closed one kept until closed, one that could not come back with why, or one not back since launch, from its ask, said so; no declaration needs a window) and what each view in the agent's pane holds now: a source that failed to load or play, said as the window holds it, and for each live page what it shows now as the window process holds it (the address it is on after the user's clicks, its title and the text in its viewport, from one snapshot of the page the pane was admitted with), or why it could not be read (refused, not seen, an earlier source still in the window, failed); every field and the words built from the same values through the redactor browser.read_text uses, an address's user and password dropped; marked as web content; with no window, the views are said unread beside the declaration |
| `AppToolExecutor+PaneRoom.swift` | The room pane.room reads and pane.show and pane.hide answer with: the own window frame, as applied, of a pane out of its conversation, each display's visible frame, the HUD's panes, every pane window of the agent's and the frontmost app's windows (name and frame), as fields with their coordinate origin, and the rule for place, x, y, width and height; hud.set: the HUD chat and layout lock through the window, and the standing choice saved in the preferences with no window needed: the HUD's glass (`glass`, a `GlassLook` or default), hud.set saying the glass as saved and pane.room as the window resolved it (whether Reduce Transparency draws it solid included), with its measured contrasts; a show's answer saying whether its height settled to the revision it showed, or why not; which part of a place or size was not applied because the layout is locked or the user's hand has the pane (`held`); a show's answer saying the window's one presentation of the pane (`presentation`) and a room's saying each pane this conversation holds (`presentations`), in the window's words, from the host each pane is out to as this body knows it and the presentation the window has mounted, never a guess from the mode; a glass argument read once (`glass`); pane.room also says which panes kept did not come back, and this conversation's closed panes a show brings back |
| `AppToolExecutor+PartRun.swift` | Part admission, previews, stopped-run checkpoints from the private journal, Desk reservations and settlement |
| `AppToolExecutor+Photos.swift` | `AppToolExecutor`, `runPhotosRead`; Read-only PhotoKit metadata and permission remedies |
| `AppToolExecutor+QuietMind.swift` | Owner previews precede bootstrap and effect callbacks |
| `AppToolExecutor+QuietSelfAdmin.swift` | `AppToolExecutor`, `performMacSelfAppRoute`, `behind`, `quietPosture`, `freshQuietPosture`; posture |
| `AppToolExecutor+RecordRead.swift` | `record.read`: Live turn notebook or a historical count, grouping and page of the agent's own record |
| `AppToolExecutor+RepairReport.swift` | A helper or scheduled run tells the agent what blocks it |
| `AppToolExecutor+ReplyRelease.swift` | Letting go of a reply no door can carry, and turn reconciliation |
| `AppToolExecutor+ScriptHost.swift` | Bind an app turn to the script host |
| `AppToolExecutor+SenseMake.swift` | `AppToolExecutor`; Author captured material under owner-off authority |
| `AppToolExecutor+Senses.swift` | Gated corner reads and in-turn acts |
| `AppToolExecutor+ToolSchemas.swift` | `AppToolExecutor`, `appToolSchemas`, `modelSchemas`; the agent's hand, kept across launches in `chat/hand.json` and drawn again when One Door's kept-hand rule does not keep it |
| `AppToolExecutor+TurnRecord.swift` | `turn.record`: the record the turn faces' projection keeps of a turn (by default the calling turn, else the one named), read whole with the time it was read, or refused when the app holds no record of that turn (or, in a turn an untrusted peer steers, when it is another conversation's) |
| `AppToolExecutor+UpkeepTarget.swift` | The copy an act names, or the ones it could have named |
| `AppToolExecutor.swift` | Composition, presentation binding and platform entry |
| `AppToolPresentationBinding.swift` | A turn’s attached host and presentation |
| `BrowserAnswers.swift` | `BrowserAnswers`: what Chrome and the built-in browser say, told once in the structs their actions declare; a refusal, a question and a failure pass as they came |
| `BrowserRead.swift` | `BrowserRead`: a page opened, read or pictured in the agent's own browser; `BrowserStatus`: that browser and its runs |
| `BrowserToolPlatformPort.swift` | Platform browser operations |
| `ChatAnswers.swift` | `ChatPosted`, `ReplySent`, `ReplyAttached`, `ChoiceHeld`: what chat.post, chat_reply, reply.attach and chat.working_memory answer |
| `ChatToolInvocation+AppExecution.swift` | Held execution and interaction wait |
| `ChatToolPlatformPort.swift` | Platform chat adapters |
| `ChromeActed.swift` | `ChromeActed`: what an action on a page of Chrome came to, with the page after it |
| `ChromePage.swift` | `ChromePage`: one read or look of a Chrome tab: its text or its picture, and what of it is still unread |
| `ChromePageText+Access.swift` | `ChromePageText.accessWall`; a sign-in, one-time code, challenge or consent page said as one |
| `ChromePageText+Source.swift` | Source text at Chrome's frame, element and UTF-16 offset, with each select option at its own index |
| `ChromePageText.swift` | `ChromePageText`, `VisiblePageText`, `project`, `rows`, `next`, `contentVersion`; shared text, rows and versions |
| `ChromeStatus.swift` | `ChromeStatus`: the agent's Chrome tabs and how its extension is connected; `ChromeReloaded`: one reload of that extension |
| `ChromeWall.swift` | A page only the user can answer: its one card, found by the address it stands in front of and settled when Chrome says it is past |
| `DoorNotesSnapshot.swift` | Script-owned inbox snapshot and nested batch versions, handed through `AppActionExecution` |
| `DoorPageAccess.swift` | Declare page read access |
| `ExistingCornerReadOperation.swift` | Held corner-read context |
| `ExistingCornersReaders.swift` | Resolve source addresses and check read evidence |
| `ExistingCornersSourceProvider+NativeReads.swift` | Gated corner reads and observations |
| `FindAnswer.swift` | `FindAnswer`: the actions, pages and items one intent found |
| `HostAnswer+Settings.swift` | What the app's own buttons for history, quiet hours, exports and support answer |
| `HostAnswer.swift` | `HostWords`, `HostChange`: what one of the app's own buttons answers; `outcome` hands a written answer to the door, which adds its status |
| `NativeChromeNews+Delta.swift` | What changed between two whole reads of a watched page, each item followed by its own element |
| `NativeChromeNews.swift` | Chrome watch lifecycle and sense news, heard by every line that changed |
| `PaneEntry.swift` | `PaneEntry`: one pane of the agent's as every pane action takes and answers it; `PaneSpace`, `PaneSpot`, `PaneGlass`: the room its windows stand in, said by pane.show, pane.hide, pane.room (`PaneRooms`) and hud.set (`HUDSet`) |
| `PaneLooks.swift` | The last drawing of each pane or page, by width for a group of previews, seen in this turn (`PaneLooks`, a turn part `TurnDispatchClosure.withTurn` makes and clears): the very face, surface and width it was drawn at, and how far down it has been seen, so pane.look with next draws the next part of that same drawing |
| `PhotoEntry.swift` | `PhotoEntry`: a photo or video in Photos; `PhotosAnswer`: how many there are, and the page of them that was read |
| `RecordAnswers.swift` | What reading the agent's own record, letting a reply go, reporting a blocker and restoring ability state answer |
| `SenseMade.swift` | `SenseMade`: a sense tried or kept, or the material one would read; `SenseActed`: the page an installed sense gave back after its act |
<!-- END GENERATED BLUEPRINT -->

#### Approvals

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Approvals/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Approvals/ -->
| File | Owns |
|---|---|
| `ApprovalActionText.swift` | `ApprovalActionText`: approval action/reason presentation; original arguments remain execution authority |
| `ApprovalChatCards+Interactions.swift` | Conversation mirrors and Telegram receipts read the matter's doors; every answer settles the origin |
| `ApprovalChatCards+TakenBack.swift` | The rows that asked for a taken-back ask stop asking in each conversation that holds one |
| `ApprovalChatCards.swift` | One mirror writes the ask's card in the user's conversation when owed, then accepts the door with the row |
| `ApprovalExecution+ApprovedTurn.swift` | Approved effect turn constructed from its host context and resolution envelope. |
| `ApprovalExecution+Browser.swift` | Retain returned browser outcomes until receipted. |
| `ApprovalExecution+Connectors.swift` | Connector approval replay and verified execution |
| `ApprovalExecution+Reconciliation.swift` | Approval execution reconciliation and Desk settlement |
| `ApprovalExecution+Replay.swift` | Exact chat tool approval replay interpretation |
| `ApprovalExecution+Settlement.swift` | Provenance checks precede spend; receipts precede continuation. |
| `ApprovalExecution+Subjects.swift` | Domain outcomes feed shared settlement. |
| `ApprovalExecution+TakenBack.swift` | An ask nobody answered that is taken back leaves everything that waited on it: the steps queued after it and its rows in the conversations; its record stays |
| `ApprovalExecution.swift` | Shared tap or user-message authority; approval execution retains outcomes until receipt settlement |
| `ApprovalInboxInjectionApprovalVerifier.swift` | Verify exact injection approval against the inbox |
| `ApprovalLoadFailurePresentation.swift` | Explain a failed approval read with the retained row count |
| `ApprovalNotificationDelivery.swift` | Approval observation delivers conversation cards; ForPerson owns the inbox reading and owed doors |
| `ApprovalRequest+Recovery.swift` | Project retained approval decisions and recovery routes |
| `ApprovalTransactionEffects.swift` | Host effect port for approval execution and approved replay. |
| `ApprovalsFacade.swift` | Publish checked approval reads and compare and settle decisions |
| `DeskClickApprovalFiler.swift` | Check the saved decision returned by `ApprovalInbox` for a local Desk click |
| `ICloudChatFileAccessPolicy+ApprovalJSON.swift` | Core JSON projection of the phone chat file-access ceiling. |
| `InboxCardActions.swift` | Inbox actions change the matter's reading; putting away an open ask first declines through its resolver, and one whose approval is gone is only put away |
| `MacChatTurnApproval.swift` | canonical turn approval projection, card visibility and inline authority state |
| `MemoryApprovalTransactions.swift` | `MemoryApprovalTransactions` enum; `applyResolvedKindBackfill`, `stageKindBackfillIfNeeded` |
| `NativeAgentChatApprovalFiler.swift` | File chat approval requests, with exact peer attribution and the names of the agents they are about as they were known then |
| `REMLessonOrigin.swift` | `REMLessonOrigin`; Idempotent origins preserve source disclosure. |
| `Turn+Approvals.swift` | `ApprovalResolutionProvenance.resolvingTurn`: tap envelopes; message records recreate no user authority; a card whose record of who steered it does not read is steered by an agent nobody named |
<!-- END GENERATED BLUEPRINT -->

#### PersonDelivery

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/PersonDelivery/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/PersonDelivery/ -->
| File | Owns |
|---|---|
| `AttentionDelivery.swift` | Define attention delivery intent |
| `AttentionDeliveryPorts+EngineDelivery.swift` | Connect phone and engine attention delivery |
| `AttentionDeliveryPorts.swift` | Host ports classify delivery and say what became of the file that went with the words; phone receipts never imply acceptance |
| `AttentionOrigin.swift` | Carry the source attribution for an attention delivery |
| `AttentionOutcome.swift` | Carry the observed transport result of attention delivery, with what each door did with the file its words carried |
| `AttentionRouter+HeldDelivery.swift` | Watch what is owed, what is in front and whether the user is here; release ForPerson's owed deliveries, the answers one phone alert can tell together, let go what the user has read past or a newer note replaced while it was held and retain failed observation results |
| `AttentionRouter+Known.swift` | A reply that was on this Mac's screen when the user touched it is seen; what the user knows, by any evidence, or has since read past is taken back from the Mac's banners and the phone's alerts, an alert that told several things only once none of them is new |
| `AttentionRouter+Policy.swift` | The user's door rules: paired phone, originating thread, Mac while the user is there; quiet hours |
| `AttentionRouter+RequestedResults.swift` | Direct and recovered private helper reports share one checked delivery per run. Requested results and person notifications are acknowledged once filed, for the matter owes its own doors, and are named by what was asked |
| `AttentionRouter+Way.swift` | The nearest quiet way to the user now: requested reminders even in an open conversation, other news held while the conversation is before them, here or on their phone, their own thread, the Mac they are at (unless they touched their phone since), else the phone, which stays owed while the Mac has told them; and which owed answers one phone alert tells together |
| `AttentionRouter.swift` | Reserve attention deliveries and private helper reports in flight and settle their outcomes |
| `AttentionSurface.swift` | Define eligible attention delivery surfaces |
| `CarriedFile.swift` | `CarriedFile`: the picture or file a matter takes with its words, and what a door that took the words did with it, kept as that delivery's evidence and on each file of a reply; whether it went, went as a smaller copy, stands in the conversation, was not sent or is unconfirmed is said from here alone |
| `InFront.swift` | `InFront`: the conversations drawn on this Mac's screen now, each window's own, with the replies on the screen, each since when, and those that left it after the user touched the Mac, until that is kept |
| `NativeAgentEngine+NotificationActions.swift` | `NativeAgentEngine.handleNotificationAction`; Authenticated native response admission: a banner's Approve or Decline decides only the request it showed, by the fingerprint made with its words (`ShownRequest`), and one without a fingerprint is opened to read |
| `NativeAgentNotificationActions.swift` | Handle notification responses and copy callback values |
| `NativeAgentNotificationPostResult.swift` | `NativeAgentNotificationPostResult`: confirmed native delivery fields |
| `NativeAgentNotificationRoute.swift` | Define notification route, Desk handle, card and message keys |
| `NativeAgentNotifications+MemoryReview.swift` | Post memory review notifications through the native notification owner |
| `NativeAgentNotifications.swift` | Post Mac notifications, each carrying the page, card or very message it announces, take back what the user knows, and settle callbacks, authorization and shutdown |
| `NativeAgentScheduledProactiveScan.swift` | Checked source opportunities, a waiting approval named by its own reference and forgotten once it stops waiting, each with the agents it came from; ProactiveScanArguments owns admission and execution |
| `NotificationDefaults.swift` | `NotificationDefaults`; Shared title resolution. |
| `Unasked.swift` | The saved reach for unrequested news, applied once at filing and checked against the same choice before dispatch |
<!-- END GENERATED BLUEPRINT -->

#### BackgroundWork

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/BackgroundWork/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/BackgroundWork/ -->
| File | Owns |
|---|---|
| `AssistanceCardContent.swift` | Assistance content supplied to background work |
| `BackgroundWorkLease.swift` | `BackgroundWorkLease` actor; persisted window claims and release of the holder’s newest unused claim |
| `BackgroundWorkNotificationPort.swift` | Attention notification dependency for background work |
| `BodyAwake.swift` | The body's own activity: for the app's life it is never napped and the Mac may still sleep; while a piece of work with an aim is going the Mac stays awake and the screen may sleep. Weighed again when the Desk is published, the unattended switch changes and any turn opens or closes, however it ended; each change is a beat that says what for, how long and on which power, and Diagnostics shows them |
| `BodyCommands+Making.swift` | Which of a conversation's commands made a file: the one that was running as the file was last written, the one that names it when several were; and the files its own words name, as they stood when it ended, or those words themselves when it names none; known for as long as the app runs |
| `BodyCommands.swift` | One run through launch, live output, Stop and return to the starting conversation. Keep the ending until posted and the times for Make |
| `BodyNotice.swift` | Publish and resolve one ordered body-notice episode |
| `DataRootDiskHygiene.swift` | Measure disk use and classify storage residue |
| `DataRootDiskHygieneCheck.swift` | Record daily disk accounting completion after handling its notice |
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
| `OwnWork.swift` | The user's choice of how much the agent starts on its own, its saved level, who can raise it and how a pursuit rests |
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
| `ChatHistoryIndex+Asks.swift` | The last verified user exchange in each direct chat from its own transcript membership |
| `ChatHistoryIndex+Day.swift` | Read from the history index when the user spoke and at which door, and tally a day's speech and routes by conversation |
| `ChatHistoryIndex+Integrity.swift` | What each saved conversation's lines came to for the Doctor: how many read, how many do not and which surface it began on, worked out once for a transcript's revision and shared by every check that asks |
| `ChatHistoryIndex+Messages.swift` | Resolve scoped message and heard turn references against one transcript revision, keeping follow-up delivery marks and checking each speaker before an exchange can stand as the agent's own |
| `ChatHistoryIndex+Night.swift` | One ordered reading of the settled exchanges in live conversations through the start of the night, with each source's revision and the steering of all its speakers |
| `ChatHistoryIndex+Store.swift` | `chat/index/history.sqlite`, derived from the transcripts: which rows each file holds and where they end, exchange membership, visible words, file references and receipts, and what was said filed under its words. One transcript's new rows, those its new notes changed, receipts, places and revision land in one commit, together with the lines search holds in memory. When the projector, the word rules or the tables changed, or the file is damaged, it is built again from the transcripts and says so |
| `ChatHistoryIndex+Words.swift` | The words of what was said, filed in the history index as they were counted: under each word, by blocks of 256 lines, every passage that holds it and how often. A question reads only the words it asks for, how often a word was ever said is read from the same rows, and a line no transcript holds any more takes its words with it |
| `ChatHistoryIndex.swift` | `ChatHistoryIndex`: every saved conversation as it was read, once, through its one reader (`StandingTranscript`). A file only grows, so of the one it knows it projects again only the rows that are new and those a new note lies on; a file that took another's place is read whole. Launch reads what changed while the app was closed and tells how much it read |
| `ChatHistorySearchRow.swift` | Persisted transcript row indexed for history search, how it is read back from the history index with its receipt, and the words of a message a search reads |
| `ChatHistorySessionMetadata.swift` | Shared session metadata value |
| `ConversationSearch.swift` | Saved results, visible words for Find, and Mac palette passages streamed from the history index |
| `ConversationsAtRest.swift` | `ConversationsAtRest`: what the conversations hold in memory between uses, given back together when the Mac asks for memory: the saved rows, their ends, the laid histories and the open rows of every conversation no turn is running in, and the index of every saved message, which the history database opens again. With the cached result pages and parsed tables given back too, while the Mac is short nothing is laid ahead of a turn |
| `DecodedRows.swift` | `DecodedRows`: the saved rows that are open now, one bounded store for every conversation, weighed by what they take in memory. The rows used longest ago leave first; a row that left is read from its file when it is asked for again |
| `DraftRevision+Reading.swift` | Compare the saved draft with its own user row for the opening or a joined reading. Only the attribution stays in settled history and only inserted words are quoted in judgment |
| `ExchangeRuns.swift` | Bind each room's saved rows to their exchange, following delivered additions and replacements |
| `ExchangeStarts.swift` | `ExchangeStarts`: the rows where a whole exchange begins, a run's rows held together, read one row at a time so a longer reading continues a shorter one |
| `HeardTo+Recorded.swift` | Where a spoken answer was cut short (`HeardTo`) as a saved user message carries it, secrets taken out before it is kept, and the lines the agent is told above that message: what the user held, how far they had heard and the draft they edited |
| `HistoryChatMessage.swift` | One saved message as its readers hold it: its words and the facts it is chosen by, shared by every reading of its row, and the whole row read from its file when it is opened |
| `HistoryExchange.swift` | A transcript revision's exchange membership by line, its closing reply or unfinished work, and the exchanges on either side. A shared line can have a different answer in another revision |
| `HistoryPassages.swift` | `HistoryPassages`: the one measure of what was said. Texts are cut into short passages and counted once under their words, so a question ranks every passage it may ask without walking a text. A word says less the more passages hold it, and the last exchange, asked with a message, says together no more than a short message does. A word asked for in part answers by the share of the found word it covers. New texts join as their own run and small runs fold together, and what stood before a change is cut from the run it is in, never counted again |
| `HistoryPicture.swift` | `HistoryPicture`: what every saved conversation held at one moment. Its lines, their places in the transcripts asked for and their words are one commit, so a search, a lead and one message's lookup read on while new messages are saved, and none of them sees half of a change. Rows and receipts are opened only for the lines a reader names |
| `HistoryPlace.swift` | `HistoryPlace`: where one saved message stands, its conversation and its row. The one owner of a held window's identity and of the `history:` pointer that opens it; a place saved with the message id alone still answers by that id |
| `LaidHistory.swift` | `LaidHistory`: the rows a conversation's turns replay, laid in order with what follows from each: its rendering, the widths before it, where exchanges begin and, for earlier leads, the words only this history shows (a settled line, a sent document), and for every message shown as saved the hash of its line, which `SaidLines` finds it by. A turn's rows are laid on the ones that stood before them, so only what differs is laid anew. It is made at the first key or by the first turn |
| `MomentProvenance.swift` | `MomentProvenance`: who a moment came from, read from its saved speakers, their steering stamps and its origin. Everyone in it who is not the user is named, someone nobody recorded among them, and its words and title are for this room and for whoever opens it only while the user trusts each of them |
| `ParallelMap.swift` | `Array.inParallel`: a pure read of every element across the cores, in order; a short array is read in place |
| `PriorChatSession.swift` | Participant-bound previous conversation lookup for transcript recall. |
| `SaidLines.swift` | `SaidLines`: every saved message as a search asks for it: who said it, when and in which run, and how long its passages are. It holds no words: those stay filed in the history index, and a question brings only the ones it asks for (`HistoryPicture`). A line is found by its number or its hash, and let go when no transcript holds it any more |
| `SavedRow.swift` | `SavedRow`: what is held of one saved row. Its words, who and when, the facts readers choose rows by, whether files stand with it or were shown by it, the views shown in it (each read on its own, one that cannot be read kept as a view whose drawing is missing), what its call came to, the settled line it stands behind, the hash of its line when it was laid as it was read, and the bytes it was found in, those of the notes that lie on it among them; the rest is read from those bytes when someone opens it, and is the row as it is now |
| `SessionHistoryMessages.swift` | Project the held slice into adjacent roles and shared delivered identities. Add each row's held width; the text is never walked again to size it |
| `SessionHistoryPromptRenderer.swift` | Share each row's shape across lineage and replay, resolve contact names at reading, lay what the user held and the draft they revised before their words (`hand`, never part of the words a search, lead or recall reads), render earlier leads and recall the user's last exchange outside the mind stream. Whole-input-cache routes also send the live user row in replay form |
| `SessionHistoryReader+SearchHits.swift` | On the first exact read, keep the other hits from one script's search page while the authorized transcript revision holds |
| `SessionHistoryReader.swift` | Read saved conversations: whole ones as they stand (`StandingTranscript`), the lines a check needs, and one line decoded on its own, preserving provenance and damage evidence |
| `SessionHistoryTail.swift` | Locate the held whole-turn boundary before projecting messages. Compute half-budget checkpoints and final release only when the request needs a cut |
| `SessionMessageProvenance.swift` | Preserve session-message identity, location and provenance |
| `SessionStrand+Told.swift` | `Told`: what every moment of one conversation comes to in other rooms, held beside its rows: a moment is told again only when its own rows, the conversation's name or door, a contact's name or the trust in who steered it differ (`Look`), and the next revision of the conversation begins with what stood. `Company`: whom the user trusts and what they are called, asked once for each one met while one opening is read |
| `SessionStrand+Weave.swift` | `Weave`: moments in one order that later turns only add to. An exchange of the room's own, and at the user's doors one from another of them, stands where it opened; every other moment stands where it settled. A room that is not the user's keeps other rooms' moments inside its reach and holds where they begin (`BesideWindow`) until they outgrow it |
| `SessionStrand.swift` | `SessionStrand`: the agent's life as one room sees it, a list of settled moments. The user's own exchanges stand whole in every room where the agent is itself, every other moment is one line, and one someone the user has not trusted steered is a line without words; an opening keeps which moments it saw, so only what settles after it is news; `elsewhereAudience` alone decides who may see it |
| `SettledMoment.swift` | `SettledMoment`: one exchange of a conversation once it is over: what reached the agent, what it did, what it said and who it came from (`MomentProvenance`). It is over when its answer is saved, or, with none, when its conversation has opened another after it was taken; an answer given again is the same exchange, a copied opening is none, and each keeps when it opened and when it settled. Its work folds into one line, and seen from another room the whole of it is one line, each made once for the rows it stands for. A moment whose rows and following opening are the ones it was made from (`Basis`) is that moment still |
| `Standing.swift` | `Standing`: one value per key, held between uses and brought up to now by whoever needs it. One bringing runs at a time and an arrival joins it: a waiter who is stopped leaves at once, the work runs on for the others and its failure is told to them all. Values are weighed as they are now, so what a value takes on later counts; the least recently used go first when the held weight is over its bound, and a value over it alone is not kept; asked for memory, everything not being brought or in hand goes at once (`rest`) |
| `StandingTranscript.swift` | `StandingTranscript`: the one reader of a conversation's file: its saved rows as they are now, each with the notes written over it since laid on it (`TranscriptLay`), session-bound, with the damage among them (every reading keeps each row that reads, and counts and places the lines that do not). It stands for the whole file or for the end of it from one line on, and takes in more both ways: what was added since (`next`) and what came before (`end`). Only the lines a reading takes in are read, and only a row a new note lies on is another row. Rows are laid for the turn that replays them, as they are decoded or, when they already stood, all at once, and what its moments come to in other rooms (`SessionStrand.Told`) is held beside them |
| `StandingTranscripts.swift` | `StandingTranscripts`: the conversations standing now, each by its session and file, and the ends of those not standing whole; the saved rows a writer reads under its lock, and the notes it writes over them: a late change is a note on the row it changes and nothing saved is written over; and the one call that lets a conversation go: its rows and its laid history |
| `TranscriptFile.swift` | `TranscriptFile`: one saved conversation's file as it was opened, one descriptor for each file on disk however many readings hold its rows, kept open so a row is read from the bytes it was found in after the file is replaced. A file is only ever added to; one that something else wrote over refuses the row, and the next reading starts anew |
| `TranscriptSearch.swift` | `TranscriptSearchDocument`, `TranscriptSearch` |
<!-- END GENERATED BLUEPRINT -->

#### Mind

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Mind/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Mind/ -->
| File | Owns |
|---|---|
| `ArtifactAnswers.swift` | A recorded file, image or link with the evidence for it, and the search that finds them |
| `ArtifactContext+Current.swift` | Existing paths by source and time, checked against the Mac and joined to known projects, Make versions and session changes |
| `ArtifactContext.swift` | Score and project historical artifact evidence |
| `ArtifactFindArgs.swift` | Declared arguments for `ArtifactFindArgs` |
| `CommitMemoryArgs.swift` | Declared arguments for `CommitMemoryArgs` |
| `ContextExpandArgs.swift` | Address an exact context item |
| `ContextExpandRoute.swift` | Route exact context expansion under its held call |
| `ContextLookupArgs.swift` | Declared arguments for `ContextLookupArgs` |
| `DiaryNight.swift` | `DiaryNight`: one night of the dream diary; `DreamDiaryAnswer`: the night asked for, the nights a search matched, or the index by week |
| `DreamDiaryReadArgs.swift` | Declared arguments for `DreamDiaryReadArgs` |
| `EntityEntry.swift` | `EntityEntry`: one entity of the knowledge graph; `GraphAnswer`: the overview, a search or one entity with its edges, as `graph.search` answers |
| `ForgetMemoryArgs.swift` | Declared arguments for `ForgetMemoryArgs` |
| `GetPersonaDocArgs.swift` | Declared arguments for `GetPersonaDocArgs` |
| `InnerStateAnswer.swift` | `InnerStateAnswer`: feeling, mood, cares, people and the next night as `mind.inner_state` answers them |
| `InnerStateArgs.swift` | Declared arguments for `InnerStateArgs` |
| `InnerStateProviding.swift` | Injected read port for inner-state evidence |
| `Introspection.swift` | `Introspection`: the live runtime, provider, build and conversation as `agent.introspect` answers them |
| `MemoryActions+Memory.swift` | Register recall, commit, graph and proposal actions |
| `MemoryActions.swift` | Register inner-state actions |
| `MemoryCuration.swift` | Checked memory curation and its outcomes |
| `MemoryEntry.swift` | `MemoryEntry`: a memory as every action that saves, lists, recalls, changes or forgets one answers it, with the roots, dates and sources it carries |
| `MemoryProposalReviewArgs.swift` | Declared arguments for `MemoryProposalReviewArgs` |
| `MemoryProposalsPendingArgs.swift` | Declared arguments for `MemoryProposalsPendingArgs` |
| `PersonaAppendSectionArgs.swift` | Declared arguments for `PersonaAppendSectionArgs` |
| `PersonaReadArgs.swift` | Declared arguments for `PersonaReadArgs` |
| `PersonaRestArgs.swift` | Declared arguments for `PersonaRestArgs` |
| `PersonaWriteArgs.swift` | Declared arguments for `PersonaWriteArgs` |
| `RecallMemoryArgs.swift` | Declared arguments for `RecallMemoryArgs` |
| `ScratchpadReadArgs.swift` | Declared arguments for `ScratchpadReadArgs` |
| `ScratchpadReading.swift` | What reading a conversation's scratchpad answers: one key's value, or its keys and entries |
| `SearchKGArgs.swift` | Declared arguments for `SearchKGArgs` |
| `SelfDocument.swift` | `SelfDocument`: a document of the self as every action that reads, rewrites, adds to or rests a passage of one answers it |
| `ToolDispatcher+ArtifactContext.swift` | Assemble an artifact search reply |
| `ToolDispatcher+ContextExpand.swift` | Execute a checked context expansion route |
| `ToolDispatcher+ContextTrace.swift` | Shared scope resolution for events, receipts and kept calls, whole streamed reads for code and page access checks |
| `ToolDispatcher+CurrentArtifacts.swift` | One current file search from the established records and the admitted Spotlight and session readers |
| `ToolDispatcher+DreamDiary.swift` | `ToolDispatcher`: `impl_dream_diary_read` |
| `ToolDispatcher+InnerState.swift` | Read and project inner-state evidence, including retained axis:word history |
| `ToolDispatcher+KnowledgeGraph.swift` | `ToolDispatcher`, `impl_search_kg`, `kgSeenDate`; partial search preserves causes |
| `ToolDispatcher+MemoryCommit.swift` | Commit, correction, agreement and trace evidence |
| `ToolDispatcher+MemoryCuration.swift` | Execute admitted memory curation |
| `ToolDispatcher+MemoryProposalReview.swift` | `ToolDispatcher`: `impl_memory_proposals_pending`, `impl_memory_proposal_review` |
| `ToolDispatcher+MemoryRecall.swift` | Eligibility, recall projection and paging |
| `ToolDispatcher+Persona.swift` | `ToolDispatcher`; persona reads and writes through mind; build and route owners |
| `ToolDispatcher+TraceCalls.swift` | Landed calls by action, conversation, time, turn and receipt. Untrusted steering cannot read kept arguments |
| `ToolDispatcher+WorkContext.swift` | `ToolDispatcher`: `impl_work_context` and the mail it reads |
| `TraceAnswers.swift` | What reading the agent's own record answers: an event, a dispatch receipt as one line, a page of either with what it covers, and the kept calls of one action |
| `TraceCallsArgs.swift` | What a read of one action's kept calls takes |
| `TraceEventsArgs.swift` | What a read of recorded events takes |
| `TraceFilters.swift` | What narrows a read of what the agent did: the fields events, receipts, kept calls and usage share, each action taking its own few, and how a time, a blank filter and a scope are read |
| `TraceReceiptsArgs.swift` | What a read of dispatch receipts takes |
| `TraceRows.swift` | The rows one trace read gives, filtered and written newest first as events are handed to it, and what emptied it; a page of receipts is the agent's own acts, with what the body did by itself counted beside it |
| `TraceUsageArgs.swift` | What a sum of recorded model calls takes |
| `WorkContext.swift` | What is known of a topic: its Desk items, its saved messages and its mail, each with how complete it is |
| `WorkContextArgs.swift` | Declared arguments for `WorkContextArgs` |
<!-- END GENERATED BLUEPRINT -->

#### Execution

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Execution/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Execution/ -->
| File | Owns |
|---|---|
| `AgentMade.swift` | `AgentMade`: what the agent's own creates made and no removal has taken away, so removing one is undoing its own act |
| `AnswerGround+Now.swift` | The next turn hears changes and gaps in individual reads, when a page was read and which other session ended, never a verdict on an answer |
| `AnswerGround+Readings.swift` | The owner's account question and its follow-up use the dated fields of the current sign-in, with the same find call as the door |
| `AnswerGround+Since.swift` | `SinceAnswer`: the quiet line under each answer that stood on a session of another agent which has ended since or needs the user, until a later turn there was told of it, read from where that session stands now, with the agent's page a press opens |
| `AnswerGround.swift` | `AnswerGround`: what an answer stood on, kept on its own row in the append that writes it: each file, piece in Make, session of another agent and web page its turn looked at or changed, at the revision it had, with the call that read it and whether the body did the looking or only told of it; and what the answers of a conversation still hold (`held`): the things of the last two that stood on something, and every session of another agent an earlier one stood on |
| `BodyFelt.swift` | `BodyFelt`: the one body line a turn carries for deviations the agent's turns have not been told and told faults a real pass cleared, and its said-memory |
| `Met+Keeping.swift` | After a turn, while nobody waits: the asks of the last weeks that stand without a vector get one, made from the ask's own words without the header a door put before another agent's, an ask whose words say next to nothing by themselves is kept without |
| `Met+Night.swift` | What the night is shown of the day's asks: the user's, each an entry of its id, its day, the work it took and how it ended, so work that went well can teach as a surprise does. A lesson cites the entry; the words are read from the ask through its id, here and wherever they are wanted, and an ask let go reads as gone |
| `Met.swift` | `Met`: an ask at its opening, stood beside the nearest ones already met. What those asks used and what the agent does most lately is what it offers, each action resting once it was passed over as often as it was used; what the last of them took, the repair on a challenged object and the ability that did the work come along as evidence; the ask itself is kept once the model has it |
| `ModelRound.swift` | Adapt provider movement to the model round kernel's stream |
| `ModelRoundKernel.swift` | Fit resident and helper rounds, stream prose and bound each unfinished call before dispatch |
| `NoEffectsTurnHost.swift` | Effect-free host profile shared by turn program calls |
| `ParallelToolDispatch.swift` | Group adjacent independent reads, including catalogue searches and named steps, in proposal order |
| `PersistedToolReceipt.swift` | `PersistedToolReceipt.project`; `TurnEngine.effect`: the turn program's word for what a round's calls did; `TurnEngine.leavesReading`: whether a call ended on something it read, or changed nothing, so its answer is still to be read |
| `PersonParkedCalls.swift` | `PersonParkedCalls`: the cards a call the user decided waits on, so the call resumes as the user's when the user answers |
| `ProviderToolNameMap.swift` | `ProviderToolNameMap`: stable provider-safe tool aliases with reverse mapping to canonical dispatch names |
| `ResultReading+Passages.swift` | Source passages in a delivered call, including sections, previews, selections, search hits and raw pages of a retained result |
| `ResultReading.swift` | Pair the fitted result with its call. Each successful source reader identifies paths on the receipt, including the step of a batch, independently of the projection. |
| `RoundThoughts.swift` | The thoughts, words and calls of one model reply in the order they arrived, and the message that says them back |
| `TextMarkerCodec.swift` | `TextMarkerCodec` struct; `calls`, `throughLastMarker` |
| `ToolCallCodec.swift` | `ToolCallCodec`; Offered wire grammar; dispatch stays with the loop |
| `ToolLoopSupport.swift` | `ToolLoopTraceObservation`: retained loop evidence |
| `Turn+DispatchCancellation.swift` | Hold the dispatch cancellation flag on its turn |
| `Turn+Runtime.swift` | `Turn` holds runtime state; `ChatTurnWork` holds operation dependencies and LLMCall refinement |
| `TurnAssembly.swift` | The resident agent reads a hypothetical opening through shared context preparation, with a call-local persona and bounded text |
| `TurnCallWriting+Streaming.swift` | Project a streaming tool call into its displayed name and input |
| `TurnContext.swift` | Prepared turn input, reach and agent-now cursor |
| `TurnDispatchClosure.swift` | `TurnDispatchClosure.withTurn` settles the menus the turn left open, observations, directory listings, held designs, looks, shown views no row took (which end) and the turn's Codex reader after deferred work or abandonment, even on Stop |
| `TurnEngine+AfterReply.swift` | Retain private work until the reply releases or abandons it |
| `TurnEngine+AfterTurn.swift` | Record owed turns with what recall showed them and queue interpretation with sense reads and dispatch count |
| `TurnEngine+CameToMind.swift` | `TurnEngine.cameToMind(after:turn:held:sessionId:surface:)`: delivered non-preview lines first met (`FamiliarLines`) form a moment; the recorder's dispatch predicate excludes previews before familiarity and recall; whole memory reads are excluded from the same offer and held on the prepared turn at delivery, and exact whole reads join the reply judgment once delivered; successful folded and wrapped owner results form the moment alike; after a call that did not go through (`KnowHow.misses`), the one lesson about that act nearest to it past the chance bar comes before the next try, once for each act and code, spent when it is delivered; after a call that went through nothing is told; what was met is kept once the request has left; standing agreements the moment meets come before ranked memory in at most two places each round, never what the turn holds or read, when live Trust permits recall at delivery, traced as `mind.came_to_mind`; one `chat.message` address per exchange |
| `TurnEngine+ClosingWords.swift` | The one judge of `say`: whether the words sent beside a call, or returned by its script, stand on what came back, and the words a round closes with when every call in it has some that do |
| `TurnEngine+ContextAttention.swift` | Admit recall, ask the memories for the message's words (a message that points back at the last exchange is asked with it, once the conversation is read) and read attention evidence for the context build |
| `TurnEngine+ContextPacket.swift` | Assemble context flow, persona and tool catalog, then render the packet around the app parts the ask brought to mind |
| `TurnEngine+ContextPreparation.swift` | Start the reads that depend on nothing together (the conversation and the life around it, facts, core facts, intentions, catalogue, body, embedding, then what the ask brings to mind as soon as its reading stands), join them where they are chosen by, drop and read again what recall's permission changed under, share the clock and trace, and close the final summary |
| `TurnEngine+ContextRecall.swift` | Read query embeddings, user memory core and recalled memories |
| `TurnEngine+ContextSnapshot.swift` | Trace opening-request measurements and render bounded context snapshots |
| `TurnEngine+Continuation.swift` | Admit, resume and settle a retained turn continuation |
| `TurnEngine+CurrentTurnFacts.swift` | Parallel facts; the body leads each turn’s inner stream and receives delivery credit with the instructions shown |
| `TurnEngine+DeterminedReads.swift` | Follow exact determined reads and record repeated receipts |
| `TurnEngine+DispatchBookkeeping.swift` | Join dispatch bookkeeping on success, failure and Stop, skipping the user-row search for a confirmed hidden input at the same revision |
| `TurnEngine+DispatchRound.swift` | Collect whole results for attention and helpers; the model reads its receipt, or the whole one with a handle when even that passes the inline limit |
| `TurnEngine+DispatchSettlement.swift` | Retain execution, write checkpoints and settle even on Stop |
| `TurnEngine+ElsewhereAudience.swift` | `ElsewhereAudience`: whether the agent is itself in this room on this turn, and so may bring the rest of its life there: with the user at their doors, with an agent the user trusts, in its own thoughts and its own work. The one place that decides it |
| `TurnEngine+FileStanding.swift` | How the files a round's calls name stand (`FileStanding`): a file action is held once for unsaved words in a window, another process still writing or a change since the agent last read it; for a read, a send and what a command names the fact stands beside the answer, and after a write whether the window shows the new text. Each fact is told once a turn; `act.standing` says how long the look took |
| `TurnEngine+Intentions.swift` | Check the audience once, then read Desk for waking steps and the queue visible to this turn |
| `TurnEngine+MetAct.swift` | Before a call that changes something runs, it meets how its files stand (`TurnEngine+FileStanding.swift`), and what the agent wrote in it meets its standing agreements, and what it wrote beside the act's name (arguments, a script's text) its lessons about that act; the files' facts hold it and the changes after it once; the nearest memory past the bar holds nothing and stands beside the answer, which `mind.met_act` records. Reads, the agent's own keeping and a call sent again as it was go straight through, and a mind with no embedding ready is not waited for |
| `TurnEngine+ModelReceipt.swift` | What the agent reads of an `app` receipt: what it came to first and once, in words, with every field that said the same gone (a look or a script that came off is its own answer and says none); a settled call's answer, what changed, the reads it can page again and what a script that threw had read; whatever failed, waits, was cut short or has unknown effects stays whole, and what says whose words these are always stays |
| `TurnEngine+MomentsMeanwhile.swift` | What settled elsewhere since this turn's opening, told once, after the round it settled in; a room that cannot be read now is left for the next opening, which says so |
| `TurnEngine+PrivateChoice.swift` | `PrivateChoice`: what the agent chose to keep in mind for this conversation and not to say; one that cannot be read is said to be unknown, and the next one held writes the file fresh |
| `TurnEngine+SessionHistory.swift` | Bring the conversation and the life around it up to now, none of it for a turn that looks fresh, beside the other reads a turn opens with (`openHistory`), then lay this turn over them: the route's boundary, the question and what may be shown, before anything reads what the replay carries, and its trace evidence |
| `TurnEngine+StandingReady.swift` | While someone is writing, what every opening reads is read once: the user's core facts, Desk, the abilities and Context Flow's own ordering of what it holds, and the words written so far take their place among the memories exactly as the turn will ask for them. Nothing here is shown to anyone; a reading that fails is left for the turn, which reports it |
| `TurnEngine+StemEffects.swift` | `TurnEngine`: `drive` (the stem's loop: runs the agent's turn part's effects, hands it each event with each result's declared effect (and, when every call of a round has a `say` that stands, their words as `say`), logs at every host-call boundary; the agent's own `app` calls run once as their own dispatch round through the same door and gates, and a turn may act or end before any model call; the turn returns at `reply.end` and `after`, and nothing of the agent's runs after it); a `provider_failure` event carries the failure's code, work state and whether repair is owed, and an empty completion is counted as its event is recorded. A draft correction carries its size across restart |
| `TurnEngine+StemModelRound.swift` | Open, stream and settle a model round with one checkpointed correction for an oversized draft |
| `TurnEngine+StemOpening.swift` | Open the turn and resume its checkpoint with saved receipts, arrival facts and any consumed draft correction before committing delivery |
| `TurnEngine+StreamingToolLoop.swift` | `TurnEngine`: `executeContinuationTurnBody` (the stem's loop: opens the agent's turn part and its `TurnStem` (`TurnEngine+StemOpening.swift`), drives the stem (`TurnEngine+StemEffects.swift`, `TurnEngine+StemModelRound.swift`) and settles the part's run); `joinedProse`; `took` is the after-turn line, and each part called records its rounds |
| `TurnEngine+ToolLoop.swift` | Prepare offered-call dispatch, queue stopped runs and settle replies and waits |
| `TurnEngine+TurnReach.swift` | Render verified readings of one exchange together, with a single chat.message address and individual lines for delivery credit, packet news, memory receipts by atom ID and withheld-context notices |
| `TurnEngine+WorkSettled.swift` | When a turn the agent came back to is over: words are owed only to someone waiting, and settling the piece it opened for ends it |
| `TurnEngine.swift` | TurnEngine actor dependencies and retained task lifetimes |
| `TurnEngineError+ProviderFailure.swift` | Expose typed provider-failure evidence from turn errors |
| `TurnEngineError.swift` | Typed turn failures and their recovery evidence; `beforeWork` is the cause of a turn that stopped before anything was sent |
| `TurnEngineResult.swift` | Completed output, dispatch evidence and counters |
| `TurnLifecycleFirstOutputGate.swift` | Tell the first words the user could read, once, and settle the last ones, once, at the time they went out: when they streamed, or now if the finished reply ends in words that did not |
| `TurnLifecycleTelemetry.swift` | Emit payload-free lifecycle milestones, each with its time since the turn arrived: first model text, first words the user can read and last word are three |
| `TurnObservation.swift` | Turn observations and one evidence-only helper report correction |
| `TurnPictures.swift` | `TurnPictures`: the pictures a turn carries stay as sent until they pass 4 MB of base64 or 90 of them; then the oldest the model already answered after leave together, down to 2 MB, so the prefix is rewritten once. One place lets them go: out of the messages, the opening they are rebuilt from and the registry of pixels still held, and it records it |
| `TurnProgram+MetAct.swift` | What the turn's log says of what met a round's calls before they ran: the memory, the facts about their files, and which calls those held, if any |
| `TurnProgram+Recovery.swift` | Validate the saved turn log and pair starts with calls and results since the last resume |
| `TurnProgram+Shown.swift` | The turn log's record of what recall showed the model: the packet lines the program was given, matched against the opening really sent, and every delivery since; a resumed turn reads its own |
| `TurnProgram.swift` | Hold the installed turn program, step, replay and repair it within its bounds |
| `TurnQuietHoursWindow.swift` | Read local quiet hours with checked input |
| `TurnRoundEvents.swift` | Order provider movement and readable arrivals in one stream |
| `TurnStem.swift` | `TurnStem`: one turn's living state, which the stem's stages read and write from the opening to the settlement: its inputs and part, and its mutable state grouped by owner (`Wire`, what goes to the model, with `seeded`/`reseed`; `Owed`, deliveries owed once the model reads them; `Voice`, the agent's words as they stream and are kept, with `retainProse`; `Tally`, the turn's measure); the user's turn is measured as it goes (model rounds, its own calls' tokens, minutes, the longest stretch of one round's calls repeated for `took`) |
| `TurnStreamEvent.swift` | Carry transient stream events and terminal turn results |
| `TurnToolResultPointers.swift` | `TurnToolResultPointers`: tool results as handles to their exact retained bytes, each named by its message and block. `usedResults` prices finished results the model already answered after, oldest first, before saving the chosen handles; `fit` keeps a request inside the model's physical limit, letting go of thoughts, then results, then the oldest pictures. A result whose handle cannot be saved stays whole and is counted |
| `TurnWeigh.swift` | Run the turn’s effect-free weighing and choice of a free hour |
| `WindowLooks.swift` | Compare the text read from one window across the turn's direct calls and action lists, keeping the fresh frame, coverage and exact page within reach |
| `WorkLooks.swift` | `WorkLooks`: the reads a piece of work's last coming made, repeated by the body before its thought opens or beside the user's opening, held as scoped script observations with what is new in each and what that coming had already done; the work is found by what the user names or holds, a piece in Make it chose, owes or made among them |
| `WorkRows.swift` | `WorkRows`: what is new, changed, taken out or gone between two answers to the same read, row by row and field by field; how long ago is left out, except in a value the agent chose to watch, and so are the fields the read's owner says are only about the looking (`AppAction.looked`) |
<!-- END GENERATED BLUEPRINT -->

#### Cognition

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/ -->
| File | Owns |
|---|---|
| `Birth+Hello.swift` | The hello said at birth, once: the ruled opening words, written by the agent itself with no model call, then the one card for every macOS grant still off, or the look at the day when none is; the opening is written down once with its conversation and who spoke first, and every step is named by the birth, so a rerun does only what is missing |
| `Birth+Look.swift` | The look a birth takes at the user's day in the first conversation: with the first card's own continuation as it is answered, yes or not now, and as a moment named by the birth or the restart it follows, so it comes once and a quit never skips it |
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
| `NativeCognitionRuntime+Attention.swift` | Admit committed attention, serialize weighing, ignite thoughts and settle sleep; a thought opens only where `mayThink` answers, and what waited for that opens when it comes; a dream opens its thought without waking the mind |
| `NativeCognitionRuntime+BodyContinuity.swift` | Restore and persist checked organism continuity |
| `NativeCognitionRuntime+BodyEvidence.swift` | Read checked device, provider, memory, dream and approval evidence |
| `NativeCognitionRuntime+CarriedDelivery.swift` | Run habits, settle quiet readings, carry changes as news or judgment, and deliver fixed words |
| `NativeCognitionRuntime+ConversationGap.swift` | Find conversation-gap candidates and check provenance |
| `NativeCognitionRuntime+Deadlines.swift` | Register and fire coalesced cognition deadlines |
| `NativeCognitionRuntime+DreamThemes.swift` | Read cached dream themes and extract bounded themes |
| `NativeCognitionRuntime+Events.swift` | Admit cognitive events and record intake failures |
| `NativeCognitionRuntime+Expectations.swift` | Refresh the organism's expectation horizon |
| `NativeCognitionRuntime+Hearing.swift` | Hold what came in with words against everything open, once: nearness picks the few worth asking about, one question to the agent's own model says which it ends or breaks, and each owner follows; what could not be asked stays owed until the model or the embedder answers again |
| `NativeCognitionRuntime+Lifecycle.swift` | Bootstrap the mind, close admission and settle final saves |
| `NativeCognitionRuntime+LivedMoments.swift` | Journal owed moments, readmit them and settle their parts |
| `NativeCognitionRuntime+MomentFolding.swift` | Sequence and settle cognition parts, and resume interrupted folds |
| `NativeCognitionRuntime+Morning.swift` | The user's day not yet met at the Mac: their first return after a night, kept in their rhythm once Today has been offered in the window or on the HUD card |
| `NativeCognitionRuntime+Notify.swift` | `NativeCognitionRuntime.innerStateReading`. |
| `NativeCognitionRuntime+Organism.swift` | Organism signals, affect updates and debug override receipts |
| `NativeCognitionRuntime+OwnUse.swift` | What came of the agent's own time once its subject came up with the user: what its thoughts, hours and own things left on a care, stood on or passed over |
| `NativeCognitionRuntime+Preferences.swift` | `NativeCognitionRuntime` preferences, checked configuration refresh and onboarding transitions |
| `NativeCognitionRuntime+Project.swift` | Return a pursuit's outcome to the care that opened it, once the closing turn and every contributing exchange stand as the agent's own |
| `NativeCognitionRuntime+ProviderEvidence.swift` | Read checked provider-path evidence for the body |
| `NativeCognitionRuntime+ProviderLifecycle.swift` | Observe provider call lifecycle events |
| `NativeCognitionRuntime+ProviderVitals.swift` | Read persisted provider vitals and admit somatic transitions |
| `NativeCognitionRuntime+Pursuit.swift` | Observe Desk work and compare the previous and current readiness of parked steps |
| `NativeCognitionRuntime+QueueCausalRelease.swift` | Release exact causal waits with readiness checked against the current items |
| `NativeCognitionRuntime+QueueMoments.swift` | Admit and schedule exact occurrences, and carry full assignments without reposting |
| `NativeCognitionRuntime+QueueTimes.swift` | Project one Desk revision onto the clock and match timed causes, moments and carried receipts to the declaration that owes them |
| `NativeCognitionRuntime+Readouts.swift` | Read checked cognitive observatory and Doctor evidence |
| `NativeCognitionRuntime+RecallWeek.swift` | The last week of recall in counts, for `mind.why`: of the memories that came to mind and were judged, the share a reply stood on, and how many credited memories first arrived through a deliberate read; a reading, never a gate |
| `NativeCognitionRuntime+Reflection.swift` | Retain reflection work and settle its receipts |
| `NativeCognitionRuntime+Reminders.swift` | File requested fixed words at their occurrence and take the conversation's ordered copies through its own admission |
| `NativeCognitionRuntime+Replay.swift` | Integrate retained replay evidence into cognition |
| `NativeCognitionRuntime+Rhythm.swift` | Track verified-user rhythm and sense when night is due |
| `NativeCognitionRuntime+RunNow.swift` | `MindClockVerb`, `MindClockResult`. |
| `NativeCognitionRuntime+SourceWakes.swift` | Source observations, an account or model arriving among them, the live care stories handed to recall and cleared when the mind is disabled or closes, and checked care-movement consumption |
| `NativeCognitionRuntime+StudioCanon.swift` | Admit Studio canon tending and apply its checked decisions |
| `NativeCognitionRuntime+StudioWander.swift` | An hour of the agent's own: offered while the user is away, to the own thing in hand or, with empty hands, for one care, and over when they are back |
| `NativeCognitionRuntime+TurnPresentation.swift` | Project cognition for a turn and bind its presentation |
| `NativeCognitionRuntime+Undo.swift` | Admit undo and return its checked receipt |
| `NativeCognitionRuntime+Watch.swift` | Compare the chosen fields of a carried read with its last observed window and hand back the change with the read's evidence. A window that cannot be read is told once, then rests until it reads again |
| `NativeCognitionRuntime+Why.swift` | Read checked explanation evidence and disclose it at its permitted scope |
| `NativeCognitionRuntime.swift` | Hold injected cognition state and its runtime admission; a step's events are folded one after another beside the turn, and a said or finished word waits for them |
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
| `SignedPeerEvidenceStore.swift` | The newest signed contact from the phone, one kept value |
| `StudioWanderLane.swift` | Whether an hour is possible, hours taken in the user's day and when a thought last opened on each care |
<!-- END GENERATED BLUEPRINT -->

#### Connectors

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Connectors/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Connectors/ -->
| File | Owns |
|---|---|
| `AppConnectorActionPlatform.swift` | Perform platform effects for connector actions |
| `AppConnectorStatusPlatform.swift` | Read Mac-specific connector status and grants |
| `ConnectorActionPlatform.swift` | `ConnectorActionPlatform` protocol; `spotlight`, `postMessage` |
| `ConnectorActionRecord+Statuses.swift` | Check and project connector dispatch status |
| `ConnectorActionRegistry.swift` | Stored connector action registration and dispatch receipts |
| `ConnectorActions.swift` | Shared connector admission, integer input bounds, Codex handoff reads and receipts |
| `ConnectorHealthDecay.swift` | Connector proof freshness and receipt-backed health decay. |
| `ConnectorOAuthRegistry+EntryRead.swift` | Connector registry entry reads under the persistence lock |
| `ConnectorOAuthRegistry.swift` | Registry owner: `mutateConnectorRegistryEntry` |
| `ConnectorProofLedger.swift` | Latest checked connection evidence for one connector. |
| `ConnectorReadiness+Face.swift` | Connectors' accounts (in name order, each saying what it is or the one thing it needs), kept secrets and shared folders, each its own part of the page; route account effects |
| `ConnectorReadiness+Mobile.swift` | Credential-free mobile snapshots and checked mutations |
| `ConnectorReadiness+RegistryRefresh.swift` | Refresh connector workspaces and actions through `LatestRead` |
| `ConnectorReadiness.swift` | Connector snapshots, readiness observation and coalesced EventKit invalidation for Calendar and Reminders watches |
| `ConnectorRecord+Entry.swift` | `ConnectorEntry`: one connected account as the connector actions answer and take it |
| `ConnectorRecord+Face.swift` | Present connector descriptions, access labels |
| `ConnectorRecord.swift` | `ConnectorRecord`, `ConnectorActionRecord` and descriptor readiness projection |
| `ConnectorRegistryActions.swift` | Workspace registry reads and writes; disconnect intent precedes credential removal |
| `DayAgenda.swift` | Occurrence grouping across calendars for Today, the morning, Trust and Calendar reads |
| `GrantedReadings.swift` | `GrantedReadings`: one short true line per granted source ("Three things today, next at 2:30 PM."), read from the source itself with no model, and nil while the source may not be read; and what this Mac still lacks for one, a calendar or a mail account |
| `GrantedSenses+EventKit.swift` | Calendar and Reminders as the granted senses hold them: the coming days with a series as one thing, open reminders, what became of an item that is no longer there, and whose words each one is |
| `GrantedSenses+Gates.swift` | Whether a source may be read now, from Trust's switch, the shared folders and macOS's own grant as they stand, never asking for either; which reader each source has; and what changed under a shared folder |
| `GrantedSenses+Held.swift` | What each granted source last held, as digests in a private file, and what a new reading changes against it: a first reading is silent, a rewrite of the same content is nothing, each change keeps a name of its own however it is told, and what is waiting to be told is saved with the reading it came from |
| `GrantedSenses+Letters.swift` | Mail's own index and Messages through its own reader, as the granted senses hold them: what came in lately, each with its sender as the one who said it, its own id, the address it came from and what it answers |
| `GrantedSenses.swift` | `GrantedSenses`: each source the user granted (calendar, reminders, mail, Messages, shared folders) is listened to from the grant on, read when it changes and closed the moment the grant is off; a watch over the same source hears only what the sense did not; it says which source it cannot read now, since when and why, and once that one was taken away |
| `LocalPIMConnectorActions+Authorization.swift` | EventKit read/write grants, permission prompts and wizard status |
| `LocalPIMConnectorActions+Calendar.swift` | EventKit events and availability over exact date windows, distinguishing no matching calendars from no matching events |
| `LocalPIMConnectorActions+CalendarMutations.swift` | Checked EventKit calendar creation, modification and deletion. |
| `LocalPIMConnectorActions+Kinds.swift` | The reminder, reminder list, event and calendar every Reminders and Calendar action answers with |
| `LocalPIMConnectorActions+Reminders.swift` | Reminder CRUD; exact IDs; unknown saves and unavailable callbacks stay explicit |
| `LocalPIMConnectorActions.swift` | Shared EventKit grants, checked query flags and Calendar/Reminders refusals |
| `LocalPIMStore.swift` | `LocalPIMStore`: main-actor mutations, queue-confined reads and nonisolated callbacks |
| `MacIntegrationDeliveryActions+Answers.swift` | What an ask of the phone and a notification on either device answer with |
| `MacIntegrationDeliveryActions.swift` | Rooted integration execution with native evidence and shared notification delivery |
| `NativeAgentEngine+ConnectorDispatch.swift` | `NativeAgentEngine.withPartDoor`; Checked connector reads and rooted gated execution |
| `NativeOAuthFlow+Connectors.swift` | `NativeOAuthFlow`: `saveInlineConnector`, a connector card's token save (Slack, Telegram) |
| `NativeOAuthFlow+Slack.swift` | `saveSlackToken` verifies via `SlackWebAPI`; SlackCredentials owns revision-checked publication |
| `OwnPIMWrites.swift` | `OwnPIMWrites`: the exact version of each calendar event and reminder the agent itself just wrote, so that version is not news to it and anyone's later one is |
| `QueueSourceTime.swift` | Resolve an exact Calendar occurrence or Reminder under the current grants, keeping a missing reading distinct from a lost source |
| `SharedFolderEvents.swift` | `SharedFolderEvents`: macOS's own record of what changed under one folder, from the last event held, with this app's own writes left out, and when the folder itself went |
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
| `ContextStageNotes.swift` | What one opening read has to say beside its value: its times and why recall was unavailable, spoken only when the opening takes that read |
| `ContextStageTrace.swift` | Accumulate repeated context stages before reporting milliseconds, keeping explicit timings and recall outcomes |
| `ContextWindowPolicy.swift` | Context-window readout from the powering model's verified default and the input room it gives. |
| `ConversationPrefixSeeding.swift` | Thought, body, capsule, private choice, then the world; private words stay out of sent evidence; on a whole-input-cache route that live text ends the instructions and the user words go out in their replay form |
| `DerivedPersonaPinInvalidationSink.swift` | Invalidate derived pins when persona sources change |
| `DispatchContextMemoryPressureObserver.swift` | `DispatchContextMemoryPressureObserver`: cancellable shared memory-pressure subscription; ContextFlow retains policy |
| `DocumentExcerpt.swift` | Chat's bounded first reading, with the file reader's places preserved through topic selection |
| `KnowledgeGraphContext.swift` | `KnowledgeGraphContext`: bounded selectable graph atoms; canonical verification |
| `LazyContextBox.swift` | A turn shares one prompt preparation between its part's reaches and its first model request |
| `LivedMomentContext.swift` | Admit and recheck live stories and steering, reuse the vectors of unchanged moments and bring the request’s ranked exchanges outside replay and ordinary recall to the felt cares |
| `MemoryContext.swift` | `MemoryContext`: canonical records, untrusted-source entities, and the stamp of what the compiled memories were made from, so only what changed since is read |
| `NativeContextFlowConfiguration.swift` | `NativeContextFlowConfiguration`: checked modes; absent defaults; invalid unavailable |
| `NativeContextFlowRuntime+QueryEmbedding.swift` | `NativeContextFlowRuntime`: actor-owned joined embeddings and epoch-checked cache |
| `NativeContextFlowRuntime.swift` | Association audience, checked admission, joined lifecycle, health events, drain, provenance, the asks each memory has served and the judged use of what was recalled |
| `NativeContextMemoryProvenance.swift` | `NativeContextMemoryProvenance.attach`: advisory lookup on the exact lease, and what an item that came by ordinary recall is: its source and the revision of its words, never one pinned, mandatory or tied to an act |
| `NativeContextProjectionText.swift` | Normalize projection text, dates and trigger tokens |
| `OpenedSelf.swift` | `OpenedSelf`: the standing text a conversation opened with, held while the provider still keeps that conversation. Lines written into the self since are told with the current words, behind the kept history; a line taken back or changed changes the standing text at once |
| `PersonaContextFlowProvider.swift` | `PersonaContextFlowProvider`: persona mirrors built from mind, with provenance |
| `REMPinRebuildCoalescer.swift` | Coalesce REM pin rebuild requests |
| `ResidentWorkContext.swift` | Current work, how far its film is and its direct blockers for recall and waking context, without work authority |
| `SentTurnContext.swift` | What a turn sent, kept as one note on its user row: the model, the exact words, and the time stamp and origin label its replay keeps, the short form a delivered document replays in once its exchange settles, and the recent-life lines delivery committed |
| `SessionContextMeasurement.swift` | `SessionContextMeasurement`: the built request's text at the density the route last observed and its pictures at what they cost by size, checked against the physical input limit |
| `SessionContextRequest.swift` | Size the request from checked history, reuse earlier leads for the same delivered rows within a replay, carry what the opening is told beside its history, and hold whole-turn boundaries for the live request |
| `SessionContextRequestBuilder.swift` | `SessionRequestFit`: the place this route's last request held in the lineage; fit the already-read replay from it. Price the measured result replacements or whole-turn cut against the accepted prefix before saving handles or advancing the hold |
| `SessionRequestHold.swift` | `SessionRequestHold`: what a turn's requests hold from building to sending: the route's place, resolved once for the turn, its density, once for each request, and each time the held place moved on, recorded as `context.tail.cut` only when the request goes out |
| `SettledDocuments.swift` | `SettledDocuments`: the documents one turn's model was given, each with the row it came on. Their short forms are written there once, when the exchange settles |
| `StudioContext.swift` | `StudioContext`: bounded journal/canon pointers; judgments stay on demand |
| `UnreadSenseNews.swift` | `UnreadSenseNews`: bounded `news` from `SenseNewsBoard`; each item names whose words it carries; verify unread, acknowledge on output |
<!-- END GENERATED BLUEPRINT -->

#### PhoneSync

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/`

The [mobile companion](mobile_companion.md#transport-architecture) owns what a phone sees and when it is
sent. What follows is how the owners here keep it true.

The records alerts are shown from become eligible for deletion after 14 days
(`CloudKitDeviceTransport.retentionWindow`). The conversation has no such window and is no snapshot:
`ZoneHand` lays every row of it, and what leaves the Mac leaves the zone.

##### Snapshots

Snapshot encoding,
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
The phone derives uptime from Health’s `launchedAt`. Outside a rebuild, equal health facts
reuse the committed bytes.
Trust keeps only a saved policy's date. Telegram retains `observedAt` for equal
state while publishing actual `lastSuccessfulPollAt` evidence; a newer poll is a change.
Health, overview, Telegram and organism publish bare objects. The phone orders overview by `capturedAt`,
Telegram by `observedAt` and organism by `generatedAt`. The status intent dates
organism's `generatedAt`; Mac last-seen still reads transport presence. Unavailable work
carries a reason, not an activity with invented dates, and cannot remove current
phone work. Age or an omitted row cannot end it; canonical terminal evidence does.
The canonical work title is "Working on your message", carrying no message text.
The phone's signed work-state action resolves work outside the bounded snapshot
through the same exact experience lookup; missing or unreadable evidence leaves that
work unresolved and reports its cause without blocking siblings.
Page snapshots retain their epoch until their face, version,
status, error, owed state or levers change; Diagnostics carries the stable start
time and Privacy's face omits its inventory read clock. The Telegram face omits
the idle poll clock and formats reply/diagnostic source dates absolutely, so a
read alone cannot change its words.

##### What others asked

Requests in either direction stand in one table, `asked/asked.sqlite` (`Asked`),
one row for each door and key: a contact's message and the task it became, the replies
the agent owes a contact, Claude, the user and the phone mirror, the phone's messages
and actions, and [requests of the phone](mobile_companion.md#what-the-agent-asks-of-the-phone).
A row holds who asked, the digest of what was asked, how it stands, whether
it is still open, and the answer. A claim is one insert that does nothing when the row
stands, so the same key gets the saved answer and other words under it are refused; a
message and its task are written in one step. What is still open is asked of an index.
A finished row's answer goes 30 days after it was last written, as the table is written
to; its key, digest and outcome stay. A record that does not read is named, stands as
unreadable and is never done again.

A contact or Claude reply with a delivery standing marks its door, key and revision in
`reply_changes` in the same transaction. After commit and at launch, `ReplyRecovery` reads
those keys and the outstanding replies, reconciles the affected destinations, and clears
only the revisions handled. A failed reply's wake must commit before acknowledgment.
Failed work stays due through loop backoff. Only route reconciliation advances the
quiet-hours deadline. A stop retires the reply. A confirmation clears an unconfirmed
delivery even when it was the last one owed. The first read takes in the former cursor's
acknowledgments without repeating them. Reply receipts carry no job outcome or new Inbox card.

##### A message from the phone

CloudKit inbound chat reserves the authenticated envelope there before starting a turn.
`iCloudBridge` owns its typed chat schema and every mutation under the key's lock;
completion preserves reply-session, resend and publication bindings. Recovery rereads the exact
retained publication named by its transaction or an existing delivery receipt.
For a terminal error without a saved reply, `iCloudBridge` must send or durably
retain a signed, publishable error envelope for the request, session, and phone
route before ingress finishes the request.
A publication whose words are gone keeps its signed digest: the same message sent again
is known by it, and nothing empty is ever sent.
Terminal writes run through `settle`.
Rejected CloudKit envelopes create no unread local journal or payload copy.
The signed request remains reserved through the admission wait and can reenter
within its request window. The admitted operation claims execution at dispatch.
Once claimed, recovery uses the run owner's terminal evidence.
The forwarder checks `ChatCancelFlag` after session preparation, before starting
the task that can offer the message to an open turn. The execution claim checks
the same Stop owner under the admission row's lock.
Accepted CloudKit actions retain their tasks through actual settlement. An action
retired before dispatch puts its row back to `received` only while it still says
`running`.
Accepted phone turns hold their ingress Stop registration until the forwarder
settles. Signed Stop records named intent through `ChatCancelFlag`, including
for a run that has yet to arrive. Completion markers survive until their
bookkeeping succeeds. The local chat transaction retains the delivery evidence.

##### Integrity

The snapshot integrity owner observes exact snapshot files and `snapshot_skips`
before launch reconciliation. Launch checks all retained managed files and retries
skipped groups. Later passes combine changed filenames behind the writer and
verify only those files. A skip-only event checks the ledger without hashing
snapshots. Uncertain coverage requires a whole-set check. Later passes retry
skipped groups when their saved page details change.
Mac Integration permissions ride in the core CloudKit snapshot
as a canonical read projection. Generated phone replies carry JPEG previews
sharing the chat record budget. Full image artifacts remain on the Mac, and
failed preview preparation during recovery leaves the reply checkpoint owed.

##### Contact and presence

Mac receive has its own 20-second transport lifetime regardless of push proof,
phone activity or presence publication. Launch, the zone's bell, wake and network regain make
`ZoneHand` read at once, and it reads every second while a phone is looking; the
[mobile transport contract](mobile_companion.md#transport-architecture) owns it.
Signed foreground or open-voice-line phone contact supplies observed activity; the
[mobile transport contract](mobile_companion.md#transport-architecture) owns
its beat and foreground receive cadence. Pairing/status reads have one retained
task beside the conversation's read, so their latency cannot hold it.
The phone's contact loop also reads signed Mac presence. Connection facts expire
to waiting at `phoneWindow` from the bridge's single contact timestamp, even
while a remote read remains open; snapshot delivery age alone is no stale verdict.
Teardown cannot let an old transport's receive task rearm its housekeeping. Subscription registration is retained
and serialized, and metadata callbacks require their exact live query.
Phone-request teardown settles its waiter with an unknown-delivery error and
cancels the send; that send keeps its exclusion until its actual exit.
Mac presence publishes on launch, app activation/deactivation, wake, network regain
and completed conversation edges, with a 240-second beat those edges do not move.
It carries no page: pages are built and sent only while a phone looks. `BackgroundLoops` owns that deadline and
a 300-second due-only reconciliation cadence; the transport owns independent
20-second reads. Start/stop registration
changes are ordered, and late publication cannot update a new lifecycle.
Skipped beats are health-neutral: only a successful current publication can clear
an unresolved presence failure. Missing CloudKit transport, unsettled pairing,
or a phone deliberately paired elsewhere makes publication ineligible, not
failed. Each completion schedules the next protocol renewal; an eligible failed
attempt records its failure without selecting a retry path or a different cadence.

##### Delivery

Phone delivery owns a pairing-scoped durable map of unaccepted record identities.
Verified correlated Mac progress/replies/action responses retire that ownership;
messages with no answer use the same signed progress path for acceptance.
No delivery re-signal or confirmation-poll timer runs. Missing transport or reply
evidence stays pending until an actual owner event or cancellation. Failed
no-text terminals retain a stable signed envelope in the chat ledger and complete
their presentation only after transport acceptance. Admission failure preserves queued work and exposes its cause through the
connection owner.

The phone's page catch-up runs at most once per existing
30-second foreground/voice presence beat, only while owed. The conversation's own reader starts no status
or cache work. One retained catch-up task leaves chat and presence renewal free
of status latency. Foreground/voice exit cancels it; its actual exit releases
admission. Failed reads retain their actual cause in the sync warning until
complete catch-up or reset, without changing either cadence.

CloudKit operations await their own completion/error, without an app timeout race
or custom SDK resource limit. Transcript and work-activity
publications enter the existing snapshot writer immediately; its completion owns
the dirty follow-up. Each pass consumes pending face changes at capture and
flushes changed bytes before publication. Later changes queue one follow-up pass.
Faces encode as a complete dictionary or fail that group. The writer uses an
in-memory face digest to skip equal writes.
The waiting list hands each checked Desk reading to `DeskNeedsUser` on the resident Mac.
It reconciles on the first reading and when the waits or their wording change. A failed read or
publication keeps its cause and retries on the next Desk reading. Replacement precedes retirement.
Only a Mac with the widget and shared group follows the Desk and display name for widget updates.
The widget shows Desk work and the waiting count. Turn movement does not publish either one.
The same visible status keeps its original update time.

`TranscriptsFacade` checks file revision and index acknowledgment around the read.
The builder reuses compressed group statuses for equal committed bytes and disk
stamps. The face budget check shares the same exact-byte encoder memo
as publication. Settled overview values and checked routing
preferences reuse their last encoded bytes when their inputs are equal.
`VolumeIO` reads the local snapshot cache. The writer awaits the physical commit and checks its lifecycle.
<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/ -->
| File | Owns |
|---|---|
| `APNSSender+Delivery.swift` | Transport-owned APNs fan-out, per-target receipts and confirmed token retirement. |
| `APNSSender+Readiness.swift` | Checked pairing, registration and optional APNs configuration. |
| `APNSSender.swift` | One APNs sender actor owns bounded transport, credential state, JWT reuse/expiry, rejection holds and signing |
| `ChatDeliveryReceiptStatus.swift` | Saved outbound receipt vocabulary, including pre-dispatch refusal, and delivery confirmation. |
| `DeskNeedsUser.swift` | One Desk question per occurrence of an item's wait on the user, read whole from the experience store; wording changes refresh it, the user's answer holds for the rest of that wait, and the wait ending or the item leaving the Desk closes it |
| `DeviceSync.swift` | Canonical-root phone runtime composition, Desk attention delivery and what a phone and this Mac tell each other the user knows. |
| `DeviceSyncStorage+OwedOutcomes.swift` | The outcomes still owed to the phone, and each message between the two that could not be read |
| `DeviceSyncStorage.swift` | Serial phone storage work. |
| `EngineDeviceSyncPlatform.swift` | Platform-supplied Mac effects for phone requests |
| `EngineICloudIncomingTurnPort.swift` | Admit and settle incoming CloudKit turns |
| `MacPhoneRequestChannel.swift` | Each call waits only for its own send and answer. Leaving the call releases its waiter and leaves the request with the zone. |
| `MacSyncActionRouter+Face.swift` | Phone Face reads and action responses. |
| `MacSyncActionRouter+Helpers.swift` | `MacSyncActionRouter`: `helpersAction` |
| `MacSyncActionRouter+Made.swift` | The real file behind one version of a Make piece the phone opened, handed over one part at a time, a film of places as the one video they make, a smaller copy of one too big to bring; a file that changed between parts is said, never mixed |
| `MacSyncActionRouter+Notifications.swift` | Phone push registration and the exact state of named work. |
| `MacSyncActionRouter+Table.swift` | Element-scoped phone Table mutations and checked owner readback. |
| `MacSyncActionRouter.swift` | Signed paired-phone action dispatch, a phone that newly asks to pair raised to the user, session control and selection responses. |
| `MacSyncEngine+Helpers.swift` | `MacSyncEngine`: `startHelpersSnapshotObservation`, `helpersSnapshotData` |
| `MacSyncEngine+Inbox.swift` | CloudKit actions use ledger admission, replay, recovery and settlement. |
| `MacSyncEngine+Lifecycle.swift` | `MacSyncEngine`, `start`, `stop`; Local CloudKit projection roots; one snapshot lifecycle. |
| `MacSyncEngine+Security.swift` | Pairing verification gates signing; signed responses settle ledger outcomes. |
| `MacSyncEngine+SnapshotFiles.swift` | Revisioned wire bytes, checked file commits, publication and staleness accounting. |
| `MacSyncEngine+SnapshotFreshness.swift` | Manifest-derived stale-page accounting and group build outcomes; cancelled reads remain unavailable |
| `MacSyncEngine+SnapshotProjections.swift` | Phone source reads and projections of work, Inspector and runtime state. |
| `MacSyncEngine+Snapshots.swift` | What the phone shows beside the agent's pages, built and sent while a phone looks, when a phone asks for them once, or for the Doctor's repair; with nobody looking what changed is owed to the next look. Revision-fenced passes and their shared accounting. |
| `MacSyncEngine+Storage.swift` | `MacSyncEngine`, `DeviceSyncStorage`; Checked replay/digest and ledger storage. |
| `MacSyncEngine+Telegram.swift` | `MacSyncEngine`: `telegramSnapshotData` |
| `MacSyncEngine+WorkActivity.swift` | `MacSyncEngine`, `startWorkActivityObservation`, `requestWorkActivityPublication` |
| `MacSyncEngine.swift` | Snapshot/inbox lifecycle state; durable scoped Stop and active phone turns. |
| `MacSyncInboxAction.swift` | Shared `InboxAction` alias and checked remote message and transaction identities |
| `MacSyncMobileNotificationRelay.swift` | Sole registration writer; immutable publication intents keyed by the canonical event |
| `MacSyncSnapshotIntegrity.swift` | Checked integrity reconciliation of files in the phone snapshot manifest. |
| `MemoryProposalRecord+Mobile.swift` | Encode memory proposals for the phone |
| `MobileInbox.swift` | Inbox rows projected into the phone snapshot format. |
| `MobileNotificationDeliveryReceipt.swift` | CloudKit alert receipts; optional APNs wakes never prove display. |
| `MobileSnapshotBuilder.swift` | Bounded mobile projection encoding. |
| `MobileToolCatalog+DesktopSnapshot.swift` | Project the credential-free phone tool inventory |
| `NAProviderCatalogProvider+DesktopSnapshot.swift` | Project providers and account readiness for the phone |
| `NativeAgentEngine+DeviceSyncHelpers.swift` | `botsShelfRead`, the phone's helpers snapshot and one agent thread: read alone, a sent message found by its identity without sending, or the user's words sent through the door once per message, answered by that exchange whether or not the thread could be read again |
| `NativeAgentEngine+DeviceSyncSnapshots.swift` | Read the saved rows the phone is owed, what its pages are made of, and its face actions |
| `NativeAgentEngine+PhoneInbox.swift` | The Inbox as the phone holds it: Earlier drawn with every settled card its conversations and alerts point at, since the phone finds a card only among the rows it was sent |
| `NativeAgentEngine+PhonePairing.swift` | A phone's asking to pair and the user's answer: the card raised once in the conversation the user is in (its own filing carries the banner), and the one decision Connectors, Settings and the card share, which settles that card wherever it was answered |
| `PairedPhoneStore+Entry.swift` | `PhoneEntry`: one iPhone as the pairing actions answer and take it |
| `PairedPhoneStore.swift` | Canonical pairing-array mutations; local approval authority excluded from export and sync. |
| `PairingSecret.swift` | `PairingSecret`; Device-only secret, explicit rotation and readback. |
| `PhoneInvite.swift` | The first card's last row while no iPhone is paired: a code that opens the iPhone app's App Store page |
| `PhoneRow+Bounds.swift` | A row fits its record: words too long for it, a row's or an ending's, are kept whole in a file named by the message and the words, which opens by a tap, and what still does not fit says its details are on the Mac |
| `PhoneRow.swift` | `PhoneRow`: one saved row as the phone draws it, made in one pass with its credentials taken out: whose it is and its words, what a step left changed, its card and the last drawings of its views, with what it read from outside its saved bytes to be drawn (`PhoneSources`). `form` names how it draws and rises when the same row would come out differently. A step's input and result stay on the Mac |
| `PhoneSensesGuide.swift` | Pairing guide reads canonical phone evidence and per-organ setup |
| `PhoneSources.swift` | `PhoneSources`: what a phone row is drawn from outside its own saved bytes, read at one moment: a Desk item's title, its card with the grants it reads back and the repeats before it, a view's last drawing, a file under it. A drawing says which of them it read and how each read (`Drawn`), and the row stands while every one still reads the same; one that cannot be read now changes nothing |
| `PhoneTurnPresence.swift` | `PhoneTurnPresence`: one turn's events folded into its shared presentation and whether the phone's presence line changed |
| `PhonesLooking.swift` | Which phones are looking, and at which conversation: one fact per device from its own signed word, set by looking, cleared by its leaving and ended by time elapsed on this Mac when no word comes; a removed phone is not looking. It holds a ring for what stands there, proves nothing seen, and says when the conversations in front change. It also keeps when the user last touched a phone: a message sent there, or a look that began, moved or ended |
| `SnapshotFileDigest.swift` | Snapshot payload and phone wire digests. |
| `SnapshotFileWriteResult.swift` | Snapshot file outcome with publication bytes and candidate digest when changed. |
| `SyncFacade.swift` | `SyncFacade`, `LatestRead`; Checked pairing and owed key publication |
<!-- END GENERATED BLUEPRINT -->

#### Doctor

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Doctor/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Doctor/ -->
| File | Owns |
|---|---|
| `AbilityFilesCheck.swift` | Check ability and bundled seed integrity |
| `AutoDoctorConfig.swift` | Retain checked automatic Doctor configuration |
| `ChatMessagesIntegrityCheck.swift` | Say which saved conversations hold rows that do not read, from the one reading the history index keeps of every transcript |
| `ChatSessionsCheck.swift` | Check the canonical conversation index |
| `CoreMLEmbedderCheck.swift` | Measure the installed memory model and repair its compiled cache |
| `DiagnosticsPacket.swift` | Diagnostics' packet for `native-diagnostics`: measured verdicts and row keys, what the app's other owners say is wrong, each action calling its Doctor verb |
| `DiskRoom.swift` | `DiskRoom`: whether the disk the agent's data is on still has room for what it writes, read at launch and as turns come and go; too little is told to the agent once a day and named by Doctor and by a save that failed |
| `DoctorAutoRunLoop.swift` | Run the configured Doctor pass and report its saved outcome; a run refused admission is busy |
| `DoctorChecks.swift` | Run storage first, then the others together, preserving inventory order across concurrent checks |
| `DoctorEmbeddingDownloadCheck.swift` | `DoctorEmbeddingDownloadCheck` enum; embedding download health `read`, `repair` |
| `DoctorFacade+Answers.swift` | `DoctorCheckEntry`: one check as Doctor answers and takes it; what `doctor.run` and `doctor.repair` answer |
| `DoctorFacade+CapabilityActions.swift` | Verified exports live in Doctor, publishing start and settlement to Capabilities |
| `DoctorFacade+FirstTurnRefresh.swift` | Keep the launch refresh armed across local completions and pending until Doctor measures the first eligible turn |
| `DoctorFacade+StatusChecks.swift` | `DoctorFacade`; Native Desk and Activity evidence with authored narration |
| `DoctorFacade.swift` | Shared report availability, route health, liveness and checked publication |
| `DoctorLoopHealth.swift` | `DoctorLoopHealth`, `LoopHealthVerdict`; Health and schedule rules |
| `DoctorLoopRecovery.swift` | `DoctorLoopRecovery` enum; `checks`, `repair` over core loop-manager state |
| `DoctorPlainCopy.swift` | Render Doctor status as plain text |
| `DoctorProviderPathReading.swift` | Capture route faults before catalog recovery |
| `DoctorReadings.swift` | Checked findings and recovery; explicit human_action; a failed check's remedy |
| `DoctorReadout+Config.swift` | Read, validate and set automatic Doctor configuration |
| `DoctorReadout.swift` | Persist Doctor snapshots and roll up their checks |
| `DoctorRuntime+Cognition.swift` | `DoctorRuntime`; Mounted cognition health and canonical phone authority |
| `DoctorRuntime+HealthReads.swift` | Merge live Doctor checks into reports and bound completed-report reuse for support snapshots |
| `DoctorRuntime+Measurements.swift` | Mounted provider, memory, tool, transport and organ health |
| `DoctorRuntime+Repairs.swift` | Owner repairs with receipts; search stays on its configured endpoint |
| `DoctorRuntime.swift` | Frozen repair admission, cancellation and rechecks |
| `DoctorSafeRepairPolicy.swift` | `DoctorSafeRepairPolicy` enum; `checkIDs` |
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
| `PromptPrefixHealthCheck.swift` | `PromptPrefixHealthCheck`: measured prefix/cache health from turn and provider evidence; Anthropic turns are judged against the sealed prefix, including when a hidden turn extends the last assistant message, every other provider's new turns against the previous turn's first input |
| `RunLedgerIntegrityCheck.swift` | Check run ledger integrity and retain damage evidence |
| `RuntimeJSONStoresCheck.swift` | Read saved JSON stores through checked owners where available |
| `SessionIdentityCheck.swift` | `SessionIdentityCheck.run`: session mint-site counts and source/row disagreement diagnostics |
| `StorageCheck.swift` | Check required storage scaffold, writability and room left on the disk |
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
| `DreamBackgroundWork+Surprises.swift` | Read and render settled dream surprise evidence, and what the day's asks took |
| `DreamBackgroundWork.swift` | Dream and REM settlement; care and growth approvals tell their one ForPerson face |
| `DreamCycleContracts.swift` | Dream reports (with the dreams written, each told in one line its happening carries), source ports, effect requests and receipts |
| `DreamCycleRunner+Lessons.swift` | A dream's lesson becomes one memory however often the night is retried: found by its own mark before it is written, which lasts until the dream's journal is done, it replaces only text the dream reviewed, and one that came of an ask keeps that ask's id, never its words |
| `DreamCycleRunner+Messages.swift` | Hold the night's ordered exchanges through every pass and take whole groups within the dream budget. Only a published revision leaves the reading |
| `DreamCycleRunner+PendingWork.swift` | Reconcile diary publication and deliver retained effects; a dream's publication posts it to attention as an owed happening of its own, so the dream is thought whenever the app next runs, however the night ended |
| `DreamCycleRunner.swift` | Reserve dream work, gather evidence, publish diary rows and settle effects |
| `DreamDiary+Reading.swift` | `DreamDiary.Reading`: a bounded reading of the held dreams with the dream switch |
| `DreamDiary.swift` | The agent's dreams as its memory store holds them: the night's boundary, publication, and the entries its readers take |
| `DreamEntry+Text.swift` | Project dream entry text into plain readout |
| `DreamEntry.swift` | Encode durable diary entries and retain unknown fields |
| `DreamMemoryReading.swift` | Which memories a dream may read, by one decision for every read of the night (one that is over is not read), and the changed ones in the order they could first be read: whole entries that fit, how far that reached and how many wait for the next dream |
| `DreamNight.swift` | `DreamNight`, `DreamDiaryWeeks`. |
| `DreamPart.swift` | Night-owned dream and REM policy calls; redacted evidence and checked returns before run accounting |
| `DreamPayload.swift` | `DreamPayload`, `DreamClaim`, `DreamLesson`: a lesson's replacements bound to the text the dream reviewed, about the act its cited evidence names, claimed by one lesson only; a night's second lesson about one failure folds into the first, and a lesson about a failure already written about takes that lesson's place |
| `DreamPendingWork.swift` | Journal checkpoints for diary publication, dream effects and what became of each lesson: the memory it lives in, and what it was to replace and did not |
| `DreamPersonaContext.swift` | Read the held persona and render the shared dream and REM context |
| `DreamProvenance.swift` | `DreamEntryProvenance`, `DreamClaimSection`, `DreamSourceRef`. |
| `DreamREMCycle+Consolidation.swift` | Validate REM support and generate checked proposals |
| `DreamREMCycle.swift` | Dispatch the dream and REM passes with their live providers |
| `DreamREMCycleError.swift` | Name checked diary and cycle failures |
| `DreamREMGatePolicy.swift` | Decide dream and REM admission from the supplied facts |
| `DreamREMSchedule.swift` | Project dream and REM due times in the local calendar |
| `DreamReport+Completion.swift` | Say how a dream run ended: why it did not complete, or what it wrote |
| `DreamRunReservation.swift` | `DreamRunReservation` struct; `acquire`, `release` |
| `DreamSurprises.swift` | Project counted surprise evidence for the dream: each entry one `- ` line, a heading unbulleted |
| `EngineSleep+Lessons.swift` | The lessons and hands that showed in this night's window that they do not help, each told once with its count and what is left to do: a lesson one rewrite, then a hand, or the app's fault on the Desk; a hand mended or lifted. Lessons the agent saved itself about one act are offered to it as one call the night another is saved. The agent does it, never the night |
| `EngineSleep+Night.swift` | `EngineSleep`: night cursor, decided-trial settlement and durable surprise-window accounting; a night row whose cursors do not read counts through the time it was written |
| `EngineSleep+Reading.swift` | `NightReading`: the night's look at the agent's parts, as `mind.night` answers it |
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

#### Face/Packets

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Face/Packets/`

`NativeAgentEngine` owns composition, startup, bundled seed installation
and shutdown. Building it reads nothing the window's first answer does not show; what a
turn will need, the agent's hand among it, is drawn once residents start. Its `FaceActRouter` routes typed Face commands to the
engine's owners.

`DeskFacade` builds and publishes one retained board revision using a shared
snapshot time for sequencing and row projection. It installs the next row
deadline from that revision. The deadline and system clock, time zone and
calendar-day changes trigger a refresh.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Face/Packets/ -->
| File | Owns |
|---|---|
| `BotsFace+Runs.swift` | A helper's latest runs, each opening what that run said and could not cover, and labelled when it ran under an earlier brief |
| `BotsFace.swift` | Helper schedule and standing for the index, details and brief for the thread and phone; Run once and Paused call their owners |
| `CapabilitiesFace+Abilities.swift` | In my hands first: each act a hand stands before, what the hand does, since when, how often it stood in and whether it helps, with off and remove; what has not run for a month stands together with when it last ran; then abilities under what they are for: what each does in a sentence, its state only when it is not simply on, what is broken, not watching or waiting for a yes first in its group, and its Turn on, Approve and Turn off; switched-off ones and the ones that came with the app each stand in one folded row; an opened ability carries its description, evidence, use and code |
| `CapabilitiesFace+BuiltIn.swift` | What I was built with, by what it lets me do: each feature is always there, says so on its own row when its own owner could not be read, and folds the user's levers for it; an opened feature carries what I'm told about it |
| `CapabilitiesFace+Senses.swift` | What I can read: the senses I grew or was given among what I learned, the built-in ones in one row, each saying more only when it is off, broken or was corrected; version, use, cost and why it was grown are its opened document |
| `CapabilitiesFace+Verbs.swift` | Prepare checked capability row effects |
| `CapabilitiesFace+Wakes.swift` | What wakes an ability or sense, read from the clock and its live watches: the next time, or that it is not watching, in a person's sentence; the reason stays in its document |
| `CapabilitiesFace.swift` | Capabilities answers what I can do and what I have learned to do: what I grew first (abilities by what they are for, helpers, senses), then what I was built with as one folded list; each part is read when its own owner changes, and an opened row's technical words are its document |
| `CapabilitiesFaceHost.swift` | Mac effects supplied for capability rows |
| `ConnectorFace+Agents.swift` | Connectors' agent rows: each agent once, whether we can reach each other, what was last said and what became of it if it was mine (or that this one's history could not be read, and why), opening its live thread (`page:home/agent/<id>`), its route and proof in `agent-connection:<id>`, and the user's send; Connect, Test and Disconnect ask in a new Mac chat; a read never discovers; each row is a door call, and the agent verbs no other verb runs run here |
| `ConnectorFace+Phone.swift` | Connectors' iPhone, one row whose own line is the present step (iCloud, compare the code and Pair, confirm on the phone, connected) with the act that step needs; under it the paired phones with Remove, notifications, phone senses (`ConnectorFace+PhoneSenses.swift`) and the pairing key; an act is drawn with what it does, wherever it stands; each row is a door call, and the pairing verbs no other verb runs run here |
| `ConnectorFace+PhoneSenses.swift` | Connectors' phone senses, one row each: on, off or what it still needs on the phone, and what the agent last heard of it, said as last heard and with when; a location as how closely it is known, never its coordinates |
| `ConnectorFace+Telegram.swift` | Connectors' Telegram, one row: its standing in one line with the act its present step needs (token, allow the sender, check again), who may reach the agent (allowed with Remove, turned away with Allow; a change that moves who can answer approvals asks first and names them, a group says everyone in it), mention, voice, and the bot token with its card and Disconnect; its records are one folded timeline; the Telegram verbs no other verb runs run here |
| `ConnectorFaceState.swift` | Resolve connector readiness for presentation |
| `ConversationPanes+Ask.swift` | A pane's asks: held (dimmed, a tap refused) while a turn runs in its conversation and every pane of it published again when that changes, the pane a tap's page names, the current control values a tap carries, and the words that say what on the pane asks |
| `ConversationPanes+Declaration.swift` | A pane's declaration read back as a value: what pane.show last accepted for it (view, id, the title the agent gave, what it is a view of, face or code, reads and keys as given, until, its own glass, and the place and size the agent last gave a pane kept until closed), masked as the turn's trace masks arguments, with the showing it belongs to (`revision`) for an open pane; a closed pane kept until closed answers from its ask, marked closed, one that could not come back with its cause, and one kept until closed that has not come back since launch answers marked waiting; an id no pane or ask holds is no pane |
| `ConversationPanes+Drawing.swift` | What a conversation keeps of each view shown in it: that showing's still (`PartFace.stilled`, a secret-named control or field masked by its name and every word masked as a face's input is) in one file beside its transcript (`chat/views/<conversation>/<showing>.json`, archived and cleared with it), known by its conversation and showing; the first is on disk before the view is shown (`saved` says why not), then it is written behind the view as it changes, one write at a time and the newest only, a write that failed staying owed until one lands, held back while its conversation is archived; the last, marked ended when the showing is over, tells it (`ViewSettled`) once it is written; read back off the main actor only for the conversation, showing and pane its row names, never past the size limit, with no source open; what of its open views' drawings has changed or gone to another place is one cheap value (`revisions`); a view that could not come back says why in its place, on its last still or, with none, on its title; and one come into sight (`sight`), a waiting showing woken, one that could not come back opened again or let go when the place asks, else its sources opened afresh: a file through the attachments' fence and only at the version drawn, a web picture by its address, a Make piece at its version, a movie or live page named, not played |
| `ConversationPanes+Keep.swift` | Keep: a view asked to stay becomes a piece in Make, from the user's press on its bar or the agent's own act, once however often it is asked: its face or code, reads, keys, glass and admitted addresses as its declaration, what was set in it as settings that say whose hand set each, and a fixed face's own rows lifted out of it as rows with their ids, so each can be changed by itself; the pane stays open and is that piece from then on, and showing it again with a new face lays the new design on the same piece; and the one frame every pane's code is drawn in, which lays what was set over what it drew |
| `ConversationPanes+Line.swift` | The line a view rests as (`line`): the words and tone its face gives, or its first figure; the end of the turn whose record it reads and a subject that is gone, both done; and a read that failed or went stale saying so in place of any value. Attention or failed is news until the user has read it or sent it back (`heard`): read, it is news again once the view has been read calm; sent back, that tone is never news again in that showing until the user opens it. A line that turns done ends a view the agent shows for its work: in its conversation at once, in the card once it is read, on the desktop unless the user took it out |
| `ConversationPanes+Live.swift` | A pane drawn again: its reads read once through the calling turn, its face recomputed on CPU when a control changes its input or the live feeder tells it (a read's answer, a read going stale, the pane back in sight) (`{controls, contents, reads, now}`, prepared and masked once, its masked reads the only source its compositions bind from; a read's age is stamped only when it draws), a face that fails standing as it last drew, with what was set in it and the break said beside what broke it (or alone when it never drew), and the same words and fields for every answer about it (`brokeWords`, `drewFields`), an accepted user's move published even when it draws the same, and what the pane is doing in words, where it shows left to the window's one presentation, and what a piece in Make is, or how the pane becomes one and why Keep is unavailable when it is |
| `ConversationPanes+Looked.swift` | What a drawing of a pane was, told by fingerprint and holding none of its data (`Looked`: its title and line, each section after its binds, and each source refused with its reason), and in words and fields what a later drawing does differently from it |
| `ConversationPanes+Maker.swift` | The agent's own hand on its pane: pane.set moves its controls exactly as the user's moves do (kept, saved to its piece in Make when it is one, the face drawn again, nothing rebuilt, its reads untouched), each value checked against its control's kind and bounds first, answering that the value stands and whether the view drew with it or broke and why, and pane.look's face, levers and words for a drawing apart from every window (its face first drawn again from the answers it holds, nothing read again, so the drawing and the words agree on what is stale), a closed pane that a show brings back refused `pane_closed` with how to bring it back, nothing reopened |
| `ConversationPanes+Packet.swift` | A pane's packet as JSON: setters for its controls and forms that have none, all saved controls applied in one walk of the rows, forms and canvas handles, and the values read as words |
| `ConversationPanes+Piece.swift` | A view that is a piece in Make, live wherever it is open: its declaration and its elements read from the shelf at one version (`shelved`), the pane made of them, a newer version taken into every pane that holds the piece with a setting still being saved left as the user has it, a setting moved in a pane owed to the piece itself from that moment (`owing`) and laid on it as that one element's change whether the pane stays open or not (one write at a time and the newest value only, one that failed said where it was moved), the piece standing for Make and the phone under a conversation of its own (`stand`, the newest version live, an earlier one as it was), one version drawn by itself and read as rows for a file (`tabled`), and a piece that is gone let go of |
| `ConversationPanes+Restore.swift` | Panes that can come back (every one but a deadline's, and one that reads the turn that showed it) come back, each change of the saved list one read, one change and one write, and nothing written when it could not be read (`changeKept`): each one's own ask (the title only when the agent gave one, what it is a view of, face or code, reads and keys as given, whether it stays until closed, whether it is a watch or the user took it out, what the user read or sent back, its glass, what was set in it but a form's values and secrets, and whose hand set each, its showing, when it took its place and the host it is out to, and the place and size the agent last gave its window; never the published face, whose file grants stay off disk) written beside the app's data whenever it is shown or placed (a place or size only as the window accepted it for the showing the pane still has, merged with the remembered one axis by axis), forgotten when it closes or its conversation is archived, one that is a piece in Make named by it and opened from it (else as it was saved, once that piece is gone), each open one shown again through the same show, as the same showing and through one wake however many ask, which answers for that showing alone, one in its conversation when its place comes into sight or a call names it, and one out on the desktop when the HUD comes up, back in its place until then (read under the app's own read authority, with no turn step, published only while its ask is still kept), a taken-out one's window opened quietly, in the order they were taken out, at the depth and place the user last left it (else where the agent asked), a stopped restore keeping every ask, and one that will not show kept closed with its cause (`fault`), named in pane.room and in its place in the conversation, until it is opened again there (`reopen`) or by a show, or let go (`letGo`, a hide) |
| `ConversationPanes+Settings.swift` | What the user set in a view, carried through every showing of it: the values its open showing holds, the ones saved beside a pane kept until closed, or the piece's own in Make, fitted by id to the controls and form fields the new design draws with them (drawn again until no more fit, so a control one of them reveals takes its own), what no longer fits named with why and fresh; when the new design breaks with them each is tried by itself, and only one it breaks with is left out and named; what the user moved while the show was under way fitted at its commit; and what is set in a piece saved to that piece first, whatever becomes of the view, then a kept view's settings behind its still, one write at a time and the newest only, never a form's values, a secret-named control or text the redactor masks |
| `ConversationPanes+Shape.swift` | The face of a view that was given only what it shows, composed on the CPU by the answer's shape (`composed`): the owner's own face where the app draws one, its acts gone while its source does not answer, a file, web address or piece as its own pixels with when it last changed, one number as a figure that traces its past, items with a time as a timeline, other items as a table, long words as a document, and anything else as its fields; its tone only where the answer itself states how it stands |
| `ConversationPanes+Show.swift` | A pane shown (`show`, answering with one `Shown`): what it is a view of (`of`, refused when it cannot be read), a face or code laid over it or standing alone checked, its reads read once through the calling turn, drawn with the settings the view of that id already has (`ConversationPanes+Settings`; `reset` starts them fresh), then put in its place as one showing (`begin`), what the user moved in the meantime fitted to it too; only tried with dry, it is drawn the same way, its sources admitted and answered, and held nowhere here; with only its id an open pane is shown again as it is, a view in Make is opened by its ref with its settings, one that could not come back is tried as it was (its reads read afresh, its addresses admitted afresh by this turn's previews), a new face for a pane that is a piece lays the new design on that piece, and with only id and glass the held pane's glass changes in place, nothing else; a show whose first still the conversation cannot keep, or whose turn is no longer the one to show it, refused with everything as it was |
| `ConversationPanes+Showing.swift` | `Showing`, the owner of a view's one place: the conversation, the pane's name, this one showing of it and its one state (waiting to come into sight, home in its conversation, out to the desktop or the Work pane, finishing, ended), and when it took that place, changed only through `change`, which refuses a showing that no longer holds its name or its state, so an answer, a move or an ending meant for an older showing never touches a newer one; a show made in a turn is home under its own saved row, taken out only by a place the call gives or by the user (`standing`, the fact every ask about a pane carries to the window), and stays out through a re-show, a show no row can name is out as a window; a watch rests as its line in the card while the HUD is up and at home while it is not, until the user takes it out, which a later watch of it leaves where they put it; the host out means follows the HUD as it comes up and goes (`stance`); Close puts a live view that is out back and otherwise ends it; a conversation keeps its newest 12 views live or waiting at home, whatever their until and beside its watches, the older settling where they are; and a showing whose row was never saved ends |
| `ConversationPanes+Sources.swift` | A pane's sources admitted where its face is published, never in the view: a file through the same fence attachments keep, reaching the Face as a read-only bookmark held per path; an http(s) address only where the door's own preview of browser.open_url, through the turn that showed the pane, says it would open with no card and no refusal, asked once per address per show (a pane restored with the HUD has no turn's door, so its addresses stay refused until it is shown again); a Make piece at its newest or named version (a picture by MakeStudio's measure of its file, one past 64 MB refused, a live view refused with how to open it), admitted again when the Make shelf's metadata moves, which is also when a pane that is a piece takes its newer version; a showing that is over keeps what was last drawn and reads none; each refused source kept with its plain reason for the drawing and the agent's reading, and the live pages and movies held to their budget in this pane and across panes; a file refused in a pane view's own words |
| `ConversationPanes+Subject.swift` | What a view is a view of (`of`, `Subject`): anything the app opens by its address (a page, an item on one, a job, a chat, or a name some page shows), a file on this Mac, a web address, a Make piece, or a read of a door action; the read that keeps it live, named `of` beside a face's own reads and held to the same fence, and settled on the page and item the first answer names; the id a view of it takes when none is given; and the acts of an owner's own face drawn in a view, run as that owner's page runs them only for the showing, row and call that were pressed and are still drawn there (`passed`), Trust, the Inbox and a row that answers an approval only on their own page |
| `ConversationPanes+TakeOut.swift` | A thing the user takes out of a page by hand (`takeOut`): the conversation's view of that same thing if one is live, else a new one of it by its address, standing out as one the user placed; it stays there past its end, until the user closes it |
| `ConversationPanes+Until.swift` | How long a view stays, checked once at admission: done (its line ends it, `ConversationPanes+Line`, and what it is when nothing was said), closed (the user's own word: it stays past its end until it is closed), or a deadline for this showing alone (duration or ISO time, cancelled on replacement or retirement), a closed one staying closed on a re-show; an ending finishes that showing (`finish`): its reads and levers stop, the answers it held and its `turn.record` reads read once more are drawn, and it is a still, its last; in its conversation it ends there, taken out that still is published as leaving, which the HUD lets go unless the user has hold of it; every `turn.record` read of a pane, resolved as the door resolves it, is bound to the showing turn (a re-show in a later turn rebinds it), hears its record's moves and is read once more when that turn ends (`turnEnded`), and a read naming another turn is refused |
| `ConversationPanes.swift` | `ConversationPanes`: the live faces a conversation holds as panes (shown by `ConversationPanes+Show`), each by its id under its own page key (a fixed face, whose compositions' binds draw again from its reads' answers, or code whose face(input) is drawn again from the controls the user moves and its reads' answers), read once through the calling turn; the user's press on one of its controls (the value stands, and the answer says when the view broke with it), Send (drawn only on a face holding a control or an ask), Close (bound to the presentation it was drawn on, and refused, the pane left open, when the pane held then is a newer show; a taken-out one put back in its conversation, else ended where it stands), Take out (drawn while it is in its conversation), Close alone once it is over, Keep until it is a piece in Make (`ConversationPanes+Keep`), drawn unavailable, saying why in place, while its face fails or it follows one turn, by the same one calculation the words and the act use, its own glass look over the HUD's (published with the pane), the sessions answering now (which hold their asks), each published with the host it is out to, if any, and only for the showing it was drawn for, one pane or every pane closed (a pane not open closes with nothing changed, said already closed; one that could not come back is let go), the pane a call names, the pieces a close leaves in Make named with how each opens again, and each published face's sources admitted in one step and settled as the latest read of its own presentation (an older admission never publishes over a newer show), admitted again when another pane's close frees a live slot |
| `DeskFaceItem.swift` | The selected Desk item's canonical details, dependencies, pursuit, notes and references as Desk packet facts; `DeskPieceShelf`, the Make records of only the pieces its items and the table name |
| `HomeFace+Rows.swift` | Home's sections as keyed facts with the stem's verdict codes; approvals and the night's trials as the user's levers |
| `HomeFace.swift` | Home packet for `native-home`: named owner facts, thoughts, owed, attention and gaps |
| `InboxSettledRows.swift` | A settled Inbox card's drawn row, kept until its matter, its approval record or the day its clock words are told by changes |
| `LiveFaces+Place.swift` | A read of a place the app opens (a page, or an item on one, `Read.place`): taken through the caller's own door, whose refusal is its answer, then drawn by the page's owner (`Drawn`: its face with its levers, and its own row's words and tone; an agent's work by its job's state), and heard again when its page is published |
| `LiveFaces+Read.swift` | A live face's declared reads (`{action, args?, on?, every?}`, at most 8, every at least 5 seconds; a `turn.plan` cause in a saved read is let go, since no turn has a plan) and each read's answer as the face reads it (`{value, at, age, stale}`, `value` what an ability's run returned without its run receipt, and any other action's answer without the door's receipt, a change in value, drawing, error or error code reaching the view, `{error, at, age, stale}`, or a failed re-read's `error` beside the last good `value` and `at`, stale; a stale answer also says `confirmed`, the last time a read gave it; `past` holds its good answers as they changed, `[{at, age, value}]`, every answer merged into it by one bounded merge, at most 120 within the last hour and 256 KB, kept while the face is held, filtered by age when it draws and given only the room the face input has left after the current answers and controls) |
| `LiveFaces.swift` | `LiveFaces`: the one feeder of live faces (a conversation's pane, a kept page whose notebook declares reads, withdrawn when its notebook declares none; a showing's slot is its own, so an older showing of the page never reads or withdraws a newer one's): while the page is on screen its reads are read again under the app's own read authority by their causes (a signal, the turn record's `turn.step` among them and heard only by a `turn.record` read of the turn that moved, a file, a declared interval held on the one clock; a signalled read, or a turn record's read re-checked on sight, runs once at a time with at most one more owed, its slot taken before its work starts; the bus is heard before any read is checked) and each new answer goes to the face's owner, as does a read that stops answering on its interval and goes stale; unseen, nothing reads, and a page back in sight after its answers aged is drawn again so their ages are true |
| `NativeAgentEngine+CognitionFace.swift` | Cognition and memory upkeep packets, held collection reads and canonical user commands |
| `NativeAgentEngine+CollectionPackets.swift` | Dream and graph packets, revision-bound collection demands and canonical selected items |
| `NativeAgentEngine+ConnectorFace.swift` | The Connectors page's parts, each owner's own read in its fixed place, and its verbs |
| `NativeAgentEngine+CopiesFace.swift` | Copies of me on Trust: the one row with when the last was made and where it stands, a life being made ready or waiting for a restart, and every copy opened with what it holds and Go back to this |
| `NativeAgentEngine+DeskFace.swift` | The Desk packet `native-desk` draws: its facts (a job with the day and the way it ended, whether anything is made), its rows' keys (no Reply where an approval owns the question), what waits on the user with its answers, Reminders levers, Veto key levers; names on saved handoffs checked against contacts. File links resolve against the current results and file access |
| `NativeAgentEngine+DeskWork.swift` | A commission opened on the Desk: how it stands, its small checked answer, what is uncertain, its check, the whole saved answer read from the job, and the acts the user can do on the attempt shown |
| `NativeAgentEngine+DocumentRead.swift` | Canonical document and structured page reads with held revision-checked phone continuations |
| `NativeAgentEngine+Home.swift` | Home's packet read for `native-home` with the cognition runtime's attention reading; its rows' keys carry their calls |
| `NativeAgentEngine+InboxFace.swift` | Draw what waits on the user whole, with whose words it carries, approved work still under way with its recorded decision and scope, failures, news and grouped decisions; Earlier reads its rows and their saved approvals when it is opened. Derive the permitted answer calls of a matter |
| `NativeAgentEngine+MemoriesFace.swift` | Owner-backed memory facts, row calls, review levers, search and refresh |
| `NativeAgentEngine+MemoriesKept.swift` | `KeptMemories`: every memory the Memories page counts, by when its time falls, from one reading of the store that also gives the records drawn and what the surface may see; a span's revision is the ordered list of what this surface may see in it; a short span comes with the page, a long one is read a page at a time as it is opened (`kept-today`, `kept-week`, `kept-earlier`) |
| `NativeAgentEngine+MemoryCorrection.swift` | A correction made on the memory itself: the user's sentence or edited copy sent as their own message in the conversation the window has open, where the agent weighs it as any correction; the message it went in, kept on the memory's metadata and shown while the memory still says what it was sent about; and where a memory stands (what replaced it, a correction waiting for the user, one the user sent) |
| `NativeAgentEngine+MemoryReading.swift` | One memory opened in place on the Mac (`memories.reading`, items `memory:`, `rejected:` and `proposal:`): where it stands, its words beside the form that corrects them, when it was kept, every source it rests on (how it came to be known, and each conversation it came up in leading to its own message; a dream; the memory it replaced) and what it touches in the graph; a memory that was replaced opens as past, its words only, and one the agent never went by does not open; never served to the phone |
| `NativeAgentEngine+MemorySearch.swift` | The Mac's search as the user types (`memories.reading`, item `found`): every kept memory, waiting proposal, let-go proposal and learned choice whose words hold what was typed (looked up in `MemorySearchable`, only the rows shown read whole), best first, drawn as rows by the Memories page's own part; each continuation starts where the last ended until the words are exhausted, and past two letters what means the same comes last, beneath them; the collection's revision is the memory's own and the ordered rows the words found, and a part that could not be read says so in one line |
| `NativeAgentEngine+Pages.swift` | The pages registered on `engine.pages`: the agent's pages (the part that draws each and its owner's packet read, levers included), the stem's lever pages (their native read), the Mac's reading of one memory and of a search, the agent's own pages, and the one way a tap runs a row's call (an ask's to `asked`, one on an owner's face drawn in a view as its own page runs it, the panes told which conversations are answering and which page has come into sight) |
| `NativeAgentEngine+PersonalityMinds.swift` | Personality's levers: Memory and mind (`personality.mind`, a group transaction) and Reset identity (`personality.reset`, the onboarding reset), and the owner code behind both |
| `NativeAgentEngine+PieceFace.swift` | Any piece in Make as one page packet, `page:desk/made:<ref>`, or an earlier version as it was at `page:desk/made:<ref>/<n>`, which the phone draws and the agent reads: a view as it stands with its controls, a table by its rows and cells, a document as it reads with its marks and lines, a whiteboard by its words, each change the same `piece.put` on the same element; a file by what it is; why it exists and what became of it; and `page:desk/made`, everything in Make, newest first |
| `NativeAgentEngine+TrustDecisions.swift` | One reading of a kept Trust decision for the security log and what needed the user's approval: the verdict, why, the card it filed or stood on with its answer and outcome, and an exact replay's first sender and door; read a page at a time |
| `NativeAgentEngine+TrustFace.swift` | Trust by its parts, in one order whatever their state: what I may do and what decides it (Standing, files, backups, unattended work, Pause everything, the locks), this Mac, chat, apps, macOS grants, activity, agents, then the security record and your data, each read when opened |
| `NativeAgentEngine+TrustReadings.swift` | What each granted source holds right now in one line, Trust's macOS grants (each with its own check, saying what pressing it reads or sends), activity, and what is read only when opened: how a request is checked, what needed the user, the Mac control audit, and the privacy map |
| `PersonalityFace+LatelyInMind.swift` | Personality's `lately` facts: what lately arrived in the agent's self or left it, by whom and why |
| `PersonalityFace.swift` | Personality's packet for `native-personality` and its page levers: minds at the top, reset folded at the foot |
| `ProvidersFace.swift` | Providers' one part: accounts and their dated usage first, the model groups (each distinct problem, and what a held account waits on, said once, on Model), every account in name order whatever its state, the model list (with its refresh and Cancel when the accounts cannot be read); and native group, sign-in and CLI-consent acts |
| `SettingsFace.swift` | Settings read by its parts: how it looks, where I reach the user, what I carry across chats, my inner life, reading, shortcuts and this app; a changed preference (`settingsChanged`) renews only the part that shows it; every control calls its setting's owner |
| `SettingsInnerLifeStatus.swift` | Settings inner-life runtime status and its provider, model or reapply remedy |
| `ShownViews.swift` | The views a turn's calls have shown, each saved already, that no saved row names yet: a turn part `TurnDispatchClosure.withTurn` makes, filled by a pane.show that opened a new showing and taken by the tool row saved next, whose `views` are then the views' places in the conversation; one whose row reads back as not saved, or that no row took before its turn closed, ends (`Unfiled.end`); a call with no such turn has no row to stand under |
| `TrialLevers.swift` | `TrialLevers`: the night's trials as the user's levers, one producer for every page that draws them (Home, Today) |
| `TrustChange.swift` | What a change to the saved policy would do, from the policy in force before it and the one its own writer's patch would leave (`TrustCenter.policy(after:on:)`): the standing it makes, what comes on, what a saved switch brings back, what goes off, what stays off when the standing changes, what starts asking differently and how far files reach; the words of every question Trust asks about standing, Mac control and its kinds |
| `TrustFaceGuardrails.swift` | Policy-derived guardrail rows (an attention mark on Full Mac file reach and on writing without a backup) and the lock rows read from `PermissionLaw` and levers for Trust’s shared face |
| `WorkPieceFace.swift` | A piece of work as one row (`desk/work:<handle>`): its name, what it is doing now, what the user asked that keeps it going, the version it chose, which its own row opens, or the newest thing, and since when, opening its own conversation, with the user's Stop, which ends the running round, its commands and its jobs, leaves the piece at rest and tells what ended, what is still ending and what had already left |
| `WorkPieceRow.swift` | The one row of a piece of work in the conversation that asked for it: its live view, laid under the reply that took it on, once |
<!-- END GENERATED BLUEPRINT -->

#### ScheduledWork

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ScheduledWork/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ScheduledWork/ -->
| File | Owns |
|---|---|
| `ClockWork+Cycles.swift` | The dream and REM cards' wording and today's diary entries |
| `ClockWork+ScheduledReads.swift` | Read watch deltas, without what a granted sense already heard, every changed row in the content it is heard by, and scheduled scan news |
| `ClockWork.swift` | Settle dream and REM cycles and deliver their matters |
| `IntentionClock.swift` | `IntentionClock`: a MY QUEUE rhythm's occurrences from its own anchors and end |
| `NativeAgentEngine+ScheduledWork.swift` | Attention's night (as many dreams as the day needs, one matter for them all; each dream written reaches the mind through the record, as the owed happening its publication posts; a dream pass asked for by day runs the same way) and the clock's owners: part schedules, watches, scans and helpers |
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
| `SlackReplyDriver.swift` | `SlackReplyDriver.deliver`: a reply's or a post's words and files go in the order the text has them, each once; each file keeps its own ending, one that was refused, changed or not confirmed is named and holds back nothing, and a live preview above a file that leads is taken down |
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
| `SlackTurnContracts.swift` | Slack inbound messages, files and what they share from others with who wrote it, socket replies, progress sinks, helper-event intake and handler contract. |
| `SlackWebAPI+NotificationDelivery.swift` | `SlackWebAPI.sendNotification`: a post and the file it carries go through the driver of a reply; checked preflight, API refusal and uncertain dispatch |
| `SlackWebAPI.swift` | Canonical text sends; strict response envelopes and delivery evidence |
<!-- END GENERATED BLUEPRINT -->

#### Helpers

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Helpers/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Helpers/ -->
| File | Owns |
|---|---|
| `BotArtifact.swift` | What a helper's reply shows, as its run keeps it: the attachment itself, with its identity, its place in the words, its speech and its shape, there and back |
| `BotAuditRow.swift` | Helper definition change evidence. |
| `BotDefinition+Cadence.swift` | Standing helper cadence and scheduled job timing. |
| `BotDefinition+Notebook.swift` | A helper's notebook: whole dated notes, each with the run and conversation that taught it, the newest kept within 4,000 rendered characters |
| `BotDefinition.swift` | Helper identity, cadence, automatic lifetime and on-demand availability |
| `BotDefinitionStore.swift` | Atomic definition/audit persistence, exact session ownership, typed edits and the helper's notebook beside its audit, every helper that reads listed beside the ids of those that do not; a note learned at work is refused once the helper was deleted or its assignment rewritten |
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
| `HelperStanding.swift` | A helper's one summary for the brief it has now: its last reply, its last check, the last check that covered everything and what is still missing |
| `ShelfEntry+Coverage.swift` | One wording for what a helper's check could not cover, and since when, for whoever reads the result. |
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
| `TelegramApprovalFiler+Settlement.swift` | A decision and its Telegram receipt meet in either order. Only the returned message is edited and only a confirmed edit settles that copy |
| `TelegramApprovalFiler.swift` | Telegram prompt transactions, buttons, answers and delivery receipts. |
| `TelegramApprovalHandling.swift` | `TelegramApprovalHandling`: a card's button or a slash decision names one action of its matter's Inbox row |
| `TelegramAssistantDeliveryDriver.swift` | `TelegramAssistantDeliveryDriver`, `onDelta`, `finalize`: join before the final send, whose messages and files go in the order the reply has them, each once, a file larger than the door takes as its smaller copy; each file keeps its own ending, and one that was refused, changed or not confirmed holds back nothing and is named in the reply |
| `TelegramBot+APIHelpers.swift` | `_tgBuildBotURL`: canonical path-segment and query encoding for Telegram Bot API URLs |
| `TelegramBot+CommandPolicy.swift` | Parts author menu/help words; native code owns reserved controls, provenance and writes |
| `TelegramBot+Commands.swift` | Telegram slash commands dispatched into their destination conversation. |
| `TelegramBot+Config.swift` | `ownerUserId`, `readConfigurationStatus`: locked grants and revisions |
| `TelegramBot+ModelSelection.swift` | Telegram model menu construction and callback controls. |
| `TelegramBot+PartPolicy.swift` | Parts draw checked choices; native code owns callback admission and routing writes |
| `TelegramBot+Restart.swift` | Telegram restart command admission and reply settlement. |
| `TelegramBot+Settings.swift` | Mobile operation prerequisites delegate saved field validation to `TelegramConfig.validateSavedConfiguration` |
| `TelegramBot.swift` | Telegram bot client, checked configuration and send lanes. |
| `TelegramBotError.swift` | Telegram request and transport failure wording. |
| `TelegramCallbackPayload.swift` | Shared Telegram callback envelope identity and command admission. |
| `TelegramChatHandling.swift` | Sender identity stays separate from chat identity; what the message hands over from others travels beside its words; handlers return reply faces |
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
| `TelegramNotificationDelivery.swift` | `TelegramPollLoop.sendNotification`: a post and the file it carries go through the driver of a reply; words are accepted only when all of them arrived, partly accepted words stay unknown, and whatever became of the file, its words stay accepted |
| `TelegramProgressFace.swift` | Per-card epoch and LatestRead cache over redacted facts; parts author progress words |
| `TelegramProviderRoutingBridge.swift` | The shared Chat model and account catalog for Telegram. |
| `TelegramReplyContext.swift` | The Telegram message another one answers: its number, who sent it, its words and the rest of it as Telegram gave it |
| `TelegramRestartBridge.swift` | Authorized Telegram restart and deferred termination after reply attempt. |
| `TelegramRichMessageRenderer.swift` | Render Telegram rich messages for destination delivery. |
| `TelegramSessionStore.swift` | `TelegramSessionStore`: locked mint/adoption; shared anchor selects the user's DM |
| `TelegramStatus.swift` | Telegram connection health, with extensible status coding. |
| `TelegramTestResponse.swift` | Telegram reply delivery and result models |
| `TelegramTestResult.swift` | Telegram setup send result and destination decoding. |
| `TelegramTurnCardLedger.swift` | Durable Telegram turn-card state and unchanged-write detection. |
| `TelegramTurnCardRestartRepairer.swift` | Telegram turn-card restart recovery and repair-flight ownership. |
| `TelegramTurnControls.swift` | `TelegramTurnControlCallback`: active-turn control markup and callback decoding retaining forum-topic identity |
| `TelegramTurnPresentation.swift` | `TelegramTurnPresentationPhase`: canonical lifecycle semantics |
| `TelegramTurnProgressCardDriver.swift` | `TelegramTurnProgressCardDriver`: the card opens beside its turn, which never waits for it; its ending waits for the opening and is kept before release |
| `TelegramTurns.swift` | `TelegramTurns`: retain ownership through receipt and ingress settlement |
<!-- END GENERATED BLUEPRINT -->

#### Parts

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Parts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Parts/ -->
| File | Owns |
|---|---|
| `AbilityAnswers.swift` | The ability every ability action answers and takes: its row, the whole reading of one version, the list and what a change came to |
| `AppScriptRunner+AnswerForm.swift` | Program answer coverage and same-action continuation |
| `AppScriptRunner.swift` | Gated JavaScript host and live argument contracts, a check reading one view of the door (`viewed`) |
| `CapabilityLifecycleCommands+Repairs.swift` | One reason, independent version-bound saves, exact retained lines and outstanding calls |
| `CapabilityLifecycleCommands.swift` | `CapabilityLifecycleCommands`, `ability_manage`, `Parts`, `CapabilityCommandOutcome` |
| `Hand+Offer.swift` | When the agent's own call is refused the way a lesson is about, and that lesson has not helped or stood beside it in this very turn, the receipt offers once in the turn to make the lesson a hand: the exact ability.save call, begun from the last call of that act that worked and the refused one. Never for a failure of the world |
| `Hand+Run.swift` | One call answered by a hand: it gets the arguments as the agent wrote them, its own calls of the verb reach the body with the standing the call came with, and what it returns is the call's answer in the verb's own form; a hand that fails fails the call and names what lifts it |
| `Hand.swift` | A hand is an ability that answers one of the body's own verbs: which verbs may have one, which hand stands before each, the lessons it carries and the failures it is about |
| `PartDoor.swift` | Hold scoped execution through the admitted app door |
| `PartError.swift` | Part failures and staging evidence |
| `PartFileReads+ByteReaders.swift` | MIME and name reads under the text budget |
| `PartFileReads+SQLite.swift` | Bounded query over a live WAL read or a private snapshot |
| `PartFileReads.swift` | Enforce declared file reach and report file-read failures |
| `PartMIMERead.swift` | `PartMIMERead`: pure saved-message reader behind `files.mime` and the native attachment save |
| `PartThoughtTools.swift` | Part thought shares the originating ToolHost and gate chain; retains uncertain effects; a kept hand no dispatcher has confirmed is drawn afresh |
| `PartWakeCoordinator+Execution.swift` | Admit and run parts and habits, retain receipts and pass on a request for judgment from any wake |
| `PartWakeCoordinator+FileWatches.swift` | Arm, confirm and release file watches for parts and the queue; a watch that is not attached says why and since when until it is |
| `PartWakeCoordinator.swift` | Index part wakes and watched reads, deliver signals and retain held work until settlement |
| `Parts+AfterUpdate.swift` | The lines of the agent's own standing abilities that name an act, an argument or an answer field this build no longer has, with what has its place, told as one happening of the body and never the same list twice; an ability found sound that calls only the body's own acts is not read again until it or the build changes |
| `Parts+BundledSeed.swift` | Parts bundled seed admission from the shipped current part contract; whether a kept version is that part |
| `Parts+CallValidation.swift` | static call-fit against current declarations |
| `Parts+Execution.swift` | pinned calls and pure faces (a face's compositions bound from the same masked input its code read); exact run admission |
| `Parts+Functions.swift` | Exact shipped and authored functions and the observations of each turn revision that changed one |
| `Parts+HTTPWire.swift` | HTTP request and bounded response wire conversion for the existing resource broker |
| `Parts+Keeping.swift` | The one admission that makes a version the working one, rehearsing its examples first; switching off and dropping, whose repairs are closed before they are said to be; owner-off authority |
| `Parts+OwnTurn.swift` | The agent's turn is the app's turn with what the agent wrote over it, kept below one line of turn.js; at launch both it and an open trial's kept version go onto the app's new turn |
| `Parts+Parameters.swift` | Declared input and save schemas |
| `Parts+Provenance.swift` | Author and steering attribution |
| `Parts+PuttingAway.swift` | The abilities that have not run for a month, with when they last ran, and the one act that puts the chosen ones away, each with the call that brings it back |
| `Parts+Reading.swift` | Resolve part call identities and exact retained reads from the checked inventory |
| `Parts+Rehearsal.swift` | Intercepted rehearsal and declared face input |
| `Parts+Returns.swift` | What an ability's verbs say they return, checked against the part's own fixtures when it is saved |
| `Parts+Save.swift` | `ability.save`: its declared arguments, checks and the exact candidate they make |
| `Parts+Schedule.swift` | The clock's own reading of a part's or sense's schedule wake: checked before it is on, each part's declared to the clock on its own, and the next time promised only once the clock holds it |
| `Parts+Staging.swift` | Stage a saved version, keep it once admitted or leave it a draft with what its examples missed, open or set aside its trial |
| `Parts+StoreSupport.swift` | Executable part store access and JSON support |
| `Parts+TurnProgram.swift` | The agent's own turn program, revised by ability.save under trial and the save law, the version it replaces kept as turn.prev.js |
| `Parts+UnkeptFace.swift` | A face no part holds yet (a conversation's pane): its source drawn, from input its caller prepared and masked once, as a candidate on the rehearsal's projection host, every primitive, action and notebook call refused |
| `Parts+Validation.swift` | Rehearsal and proof outcomes |
<!-- END GENERATED BLUEPRINT -->

#### Faults

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Faults/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Faults/ -->
| File | Owns |
|---|---|
| `Faults+Contacts.swift` | What the contacts, their conversations and the jobs given to them say is wrong with them now |
| `Faults+Core.swift` | What Doctor's checks, the background loops, the runs of this build macOS ended, turns cut short and the agent's own abilities, watches and senses say is wrong with them now |
| `Faults+Mind.swift` | What the mind says is wrong with it now: its organs' last beats, a thought that could not open, the night's cursor, turns not yet remembered and the saved profile |
| `Faults+Sources.swift` | Each owner of faults as one standing reading: how it is asked, the files it reads and the signals that move it |
| `Faults+Turns.swift` | What approvals, queue steps, scheduled reads, helpers, granted senses, Telegram and quiet hours say is wrong with them now; the clock's and the Desk's own files are Doctor's to name |
| `Faults.swift` | `Faults.now`: what is wrong now, asked of each owner in turn and named once; an owner that does not read is named too. It keeps nothing. Also a fault as a row |
<!-- END GENERATED BLUEPRINT -->

#### Copies

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Copies/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Copies/ -->
| File | Owns |
|---|---|
| `BackupTrigger.swift` | Why the daily rhythm makes a copy, as the cadence part answers it |
| `CloudFiles.swift` | One file in iCloud Drive: whether its bytes are on this Mac, whether they have been sent, and bringing them down until they are here or iCloud says why not |
| `CopyArchive.swift` | One pack: its manifest first, then the files no earlier copy holds; read once, member by member, each checked against the manifest that names it |
| `CopyFiles.swift` | What copies and exports share about files: an entry is present, confirmed absent or unreadable, digests, checked relative paths, consistent SQLite copies, durable JSON and an export registry row |
| `CopyHistory+Evidence.swift` | Finds verified continuations across copy folders and brings forward only forgets and the clock's answers to declarations the chosen life already had, only for stores the copy replaces |
| `CopyHistory.swift` | A history follows the agent across moves, a branch names one running life and the parent names the last snapshot it continued from |
| `CopyKeeper.swift` | What is being done with copies now: one being made, a life being made ready with how far it is, one that is ready, or why the last try failed; every door asks and reads here |
| `CopyLaw.swift` | One law of what a copy holds, what stays on this Mac, what is rebuilt, which folders anything can make again, which logs alone may stay behind in a crossing, and where no link may stand; the capture, the reader and the way back all ask it |
| `CopyMaker.swift` | The one writer: makes a copy in this root's own folder, leans on the packs that already hold what has not changed, publishes it whole once its own reader accepts it and, for a daily copy, once no user is waiting, and retires only an older daily copy no other copy names |
| `CopyPlace+Adoption.swift` | The copies made before each root had a folder: read once, each judged by its own manifest, and moved into this root's folder only with every copy it leans on or that leans on it |
| `CopyPlace.swift` | Where copies stand: this root's own folder in iCloud Drive, recorded in `backups/`, the same shape on this Mac when iCloud Drive is off, and the small file that says whose a folder is |
| `CopyShelf.swift` | The one reader: every copy of this agent with the newest first, the other Macs' folders under their own names, and the older forms that still load |
| `CopyStanding.swift` | What a copy stands on, answered once for the daily rhythm, Doctor, the app's readings and the page: the worst of its own archive and every pack it names, or not known while iCloud holds a record of one |
| `CopyWords.swift` | How a moment, a size and what a copy holds are said to a person |
| `CrossingPlan.swift` | The paths a restore will write and the room they need, charged where the download, staged life, database changes and scratch actually land |
| `EarlierLives.swift` | The lives set aside when the agent went back, each whole and itself a place to go back to; past the newest two, and past the newest two old restore points the old list names and nobody pinned, the disk clean-up offers them to the Trash |
| `GoingBack+Launch.swift` | Before any owner opens: what the copy does not cover crosses, the two lives are exchanged in one rename, the people the copy knew join the contacts, and the life from before is put away whole; a failure before the exchange leaves this life as it was and says why, and so is a restore an earlier version left unfinished |
| `GoingBack.swift` | Makes the next life ready beside this one while the agent keeps running: room first, each part brought down and read once, every file checked, links last |
| `JSONDecoder+NativeAgent.swift` | The one decoder for records whose dates are ISO 8601 |
| `LifeCapture+Databases.swift` | My moments and my mind held at one instant with the writes still owed to them, and every database copy left as one file that checks out |
| `LifeCapture.swift` | One reading of the whole life: owners' stores held at one instant, unchanged files in verified packs stay there and the profile is staged with memory, the contacts go as who they are, a folder its tools can make again stays, and what is left out is named with its reason |
| `LifeCopy+Entry.swift` | `CopyEntry`: one copy of the agent as the backup actions answer and take it |
| `LifeCopy.swift` | A copy of the whole life at one moment: its manifest, the receipt beside it, what a person can read about it, and the earlier forms it still loads from |
| `LifeCrossing.swift` | What crosses from this life into the next before they are exchanged: everything a copy never holds, what the user had the agent forget, what the clock already did, and conversation versions no phone has seen |
| `NextLife.swift` | The life being made ready beside this one: its folder, the one record that says which copy it is and whether it is whole, and taking it back |
| `OffDiskBackupRunner.swift` | The daily rhythm: gives cadence the observed identity change and the newest sound copy off this Mac, has the one writer make the next, and reads the same standing to Doctor and the app |
| `OldRestore.swift` | The restore an earlier version left unfinished in `backups/restore-intent.json`: which point it was going back to, what it had begun to replace and the safety copy it named |
| `ProductionExport+Archive.swift` | Owner-selected copy scopes, coherent SQLite and credential exclusions. |
| `URL+NativeRelativePath.swift` | A path inside the root, appended component by component |
<!-- END GENERATED BLUEPRINT -->

#### AgentJobs

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AgentJobs/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AgentJobs/ -->
| File | Owns |
|---|---|
| `AgentJob+Attempt.swift` | The one saved attempt of a job: its id, the digest of its exact words, what it comes after, what the other side calls it, the stop asked of it and by whom, sent and answered, the ending proved for it and a program of it that did not confirm it closed; read once from jobs saved before it existed |
| `AgentJob+Choices.swift` | What can be done with a commission now, each act named with its consequence and the exact attempt it means, derived once for the agent's reading, the return and the Desk |
| `AgentJob+Judgment.swift` | Accept, let go or continue one exact ending of one attempt without changing its delivery, and bind a commission to one Desk item |
| `AgentJob+Relay.swift` | Successive questions and one report from the live Claude caller of this attempt, reconciled with the transcript under the job lock |
| `AgentJob+Sight.swift` | Why the ending of an attempt is not known, in one saved value, with when it was last seen |
| `AgentJob+Standing.swift` | How a commission stands, in one set of words: its short label, how it ended and what about it is not certain, said the same in the agent's reading, the return and the Desk |
| `AgentJob.swift` | Saved commission, the one attempt it stands on, the ending it follows, Codex pickup evidence, shared progress and the identity of each request or ending. |
| `AgentJobFlights.swift` | Every live attempt, boarded before it starts: its halt, who waits on its stop, the drain at quit, scoped Codex observations and pickup deadlines, waiters, exclusive reopening and a working job that nothing attends. |
| `AgentJobProvenance.swift` | Job artifact provenance, its registration contract, and the make a job already registered from the same bytes. |
| `AgentJobService.swift` | Job store and transport runner selection. |
| `AgentJobStore+Attempt.swift` | The locked moves of a job's attempt: the claim taken before anything leaves, the stop saved once, and the ending saved for good |
| `AgentJobStore+Repair.swift` | Recover independently readable job records under the jobs lock |
| `AgentJobStore.swift` | Locked job persistence, report storage, the reservation and acceptance of a followed ending, exact return confirmation, reopening and retention that keeps a job whose files are undecided. |
| `AgentJobWorktree.swift` | A repo job's own worktree: the cut, its diff captured as the agent's deliverable, the agent's apply and discard |
| `AgentJobs+Assignment.swift` | The exact words a worker is given: the brief, what comes back, how this Mac will judge it in plain words, and what of an earlier session came along |
| `AgentJobs+Await.swift` | One listener for commissioned jobs and live sends, full peer readings and checked whole receipts for the agent's own lines |
| `AgentJobs+Check.swift` | The check a commission asked for, as its own step: started, seen, stopped, cut off and run again apart from the work it checks |
| `AgentJobs+Continue.swift` | agent.job self with continue: an ended line of the agent's own, started from this conversation, takes its next turn in its own conversation under the same id, keeping what it was born with and narrowed by the continuing turn's file access and peer sources, in one locked write that saves its next words first. |
| `AgentJobs+Look.swift` | Read again how one exact attempt ended in the session it ran in, never sending: an ending now certain replaces the unknown one, and the files an unfinished job left are listed without touching them |
| `AgentJobs+Reading.swift` | Read, look again at or stop a job by the attempt that was seen, and the one reading of a job the agent gets, with its choices |
| `AgentJobs+Receipt.swift` | The one receipt of the lines an await ended on: how each ended, its checked answer when small, what is uncertain and how to read the rest are placed first, and the long report takes what is left and says it is an excerpt |
| `AgentJobs+Request.swift` | Checked job place, request envelope and completion requirements. |
| `AgentJobs+Resume.swift` | Start an attempt in its own flight, end what runs when the app closes, and at launch bring each owed return and settle, follow or name unknown each open attempt by its own identity. |
| `AgentJobs+Return.swift` | Bring a job's question or ending back to the conversation that gave it, once, in the same words its reading uses |
| `AgentJobs+Settlement.swift` | Settle runner events and live sends: the attempt's ending is saved first, then its files, check and return, each kept as it is made so settling again finds them. |
| `AgentJobs+Shape.swift` | Shape a commissioned line with its helper, notebook access, provider, conversation and answer contract |
| `AgentJobs+Spend.swift` | Recorded calls by own attempt and distinct shared commissioning turns, with the inspector's logical inputs and only attempt-specific peer counters, for trusted reads |
| `AgentJobs+Stop.swift` | Save one stop on a job's open attempt or stop only its check, ask the other side, and say what it answered: stopped, already finished or not confirmed. |
| `AgentJobs.swift` | Commission and read durable jobs and live sends; show own-line actions in the reader's scope |
| `BuilderWorktreeAllocator.swift` | `BuilderWorktreeAllocator`, `resolve`, `discard`: one worktree per job |
| `ClaudeSessions+Catalog.swift` | Join Claude desktop's index with the sessions Claude Code's own records say are open, reading again only what changed; say each session's head and what was last asked, and give the story of one clear match |
| `ClaudeSessions+Reading.swift` | Find a session's transcript by its ID, read its rows from the end, watch from a saved boundary, and prove what followed one exact message, distinguishing matched relay activity from verified endings |
| `ClaudeSessions+Story.swift` | Read a Claude Code transcript from its end as exchanges, passing over the rows that say nothing about them, or only how its newest turn ended |
| `ClaudeSessions.swift` | Claude Code session reads, and bounded cross-session sends through the approved contact to a session its own record says is open |
| `CodexSessions+Reading.swift` | Codex threads and saved turns, how the turn of one exact attempt stands, and exact client matches that can wake the commissioning conversation’s active watch. |
| `CodexSessions+Story.swift` | List Codex chats by their head and last ask, read one thread's saved turns as exchanges, and prove what one exact client message got |
| `CodexSessions.swift` | Account limits and approved per-turn session reads, queue receipts and one return watch per send, with bounded file bursts and immediate live events. |
| `DeliveryEntry.swift` | One retained reply delivery by destination and standing |
| `JobDoorA2A.swift` | `A2AJobDoor`: a job as an A2A task under its attempt's message id, followed by its saved task id through read failures until it ends or is refused for good, asked to stop once with what was sent and answered saved, read first after a restart, and stopped only as the other side says so; its returned artifacts are written into the job's folder |
| `JobDoorACP.swift` | `ACPJobDoor`: one ACP session in the job's folder, its attempt claimed as the session opens, a stop confirmed only by the prompt's own answer and a denial kept apart from it, what it had said kept when it does not finish, with permission requests delegated to `JobDoorBroker` |
| `JobDoorArtifacts.swift` | Changed-file discovery and inventory for a job deliverable. |
| `JobDoorBroker.swift` | Job permission requests resolved through checked envelopes, agent Trust and user approval |
| `JobDoorClaude.swift` | `ClaudeCodeJobDoor`: stream-json jobs in a session named by their attempt, an earlier attempt found by its own words after its own row before anything is sent again, an interruption named only by the turn's own evidence, and brokered stdio permission replies |
| `JobDoorCodex.swift` | Start an exact Codex thread under the job envelope with the attempt's id on its message, find an earlier attempt by its saved turn or that id, and match an answer or a confirmed interruption to the admitted turn |
| `JobDoorOut.swift` | One owner of a job's open requests and its published events: a question, its answer and the one ending go out in the order they became true |
| `JobDoorRun.swift` | One run at a job door: its asks, the moment its words leave, and a halt that asks the other side to stop, waits for its answer and closes the connection only after |
| `JobDoors.swift` | Shared job process launch, what an attempt without its own ending is called, import of an ending found on the other side, delivery of an answer apart from cleanup, and recipe checks. |
| `JobEntry.swift` | The commission every job action answers and takes: where it stands, what it gave, what may be done with it now, and the awaited lines around it |
| `JobPermissionRequest.swift` | Job request identity, words and which of them the other side wrote, who can answer it, how, the card it stands on, and the run that carries on from its answer. |
| `JobRunner.swift` | Job runner contract: one start for a new or an earlier attempt, the run it returns and how that is halted, events, deliverables, outcomes and refusal. |
| `OwedAsk.swift` | Fold each latest ask once with the commission, receiver and Desk steps that actually name it |
| `OwedReturns.swift` | Bring every return the saved jobs still owe, say what each waits on, and scan them again whenever the store or the conversation index one waited on changes. |
| `OwnLineDoor+Standing.swift` | Where a commissioned line stands, read from its own transcript by following each card to the turn that continued it, who it runs as and under which saved assignment, and the answer that settles the same commission |
| `OwnLineDoor.swift` | Run a commissioned line's attempt as the turn that carries its id, with the current helper assignment, notebook access and saved model choice, and read an earlier attempt's own reply before giving it another |
| `Presence+Exchange.swift` | The two ends of one request, its handoffs and proof a commission holds this turn |
| `Presence.swift` | `Presence`: one session of another agent as it stands: whose it is, its title and folder, its standing since when, when its last turn stopped and what came of it, what it asks, how its last turn ended, and whether the agent said so itself or its own record did |
| `Presences+Claude.swift` | Claude Code's live sessions, last close and outstanding saved asks from the newest exchange, reading again only what changed |
| `Presences+Codex.swift` | Which Codex threads a running Codex holds open, asked of every process only when a holder may have changed and of the known holders otherwise; where each stands, from the turn marks in its own rollout file read onward from where the last read stopped, with its saved name; and how the last one that closed ended |
| `Presences+Endings.swift` | Session changes reach their watched reads and endings reach Attention while the user or a piece of work is counting on something |
| `Presences+Summaries.swift` | On request, the latest Claude exchange and the active or most recent top-level session summaries of a connected Antigravity |
| `Presences.swift` | `Presences`, the one owner of where the other agents' sessions stand: what a session that connects says of itself, filled in by the records each agent keeps, followed before they are read, read again when they change or a process ends, and published once; whether one session still runs or when it last stopped, from what is held; a process that ended is never followed again |
| `Projects+Git.swift` | Confined local Git reads and a separate read of advertised branch tips outside the checkout, without a fetch |
| `Projects+Landing.swift` | The intended branch, pull and review of a change, with independent evidence for commit reachability and pull membership |
| `Projects+Paths.swift` | Bind explicit project names to unambiguous existing roots before file and command authorization |
| `Projects+Sources.swift` | Working folders from jobs, shared folders, successful acts and the local session indexes, with source gaps kept separate |
| `Projects+Standing.swift` | One reading across projects, separating working changes, unpublished branch tips, unproved ancestry and unreachable remotes |
| `Projects.swift` | Places of work by name or path, newest first, with linked checkouts gathered under their repository |
| `RefusingJobRunner.swift` | Default job runner that refuses before an external process starts. |
| `ReplyRecovery+Queues.swift` | Reconcile marked replies and the two findings for each affected contact, including the last resolution. |
| `ReplyRecovery.swift` | Route wakes and deadlines to pending replies, saved destinations, requested results, conversations and pickup. |
| `SessionEntries.swift` | The Codex thread and the Claude Code session every session action answers and takes, their lists, and the stop of a Codex turn |
| `SessionExchange.swift` | One exchange as every read of another agent answers it, a contact's, a Codex thread's or a Claude session's: what was asked, what came of it and the evidence kept about it |
| `SessionStory.swift` | The one shape a read of another agent's session answers in: its head, its exchanges newest first, and the page they fill |
| `SessionWords.swift` | The one judge, for both session readers, of which words in a saved message are the user's and what the rest of it is; and `Told`, a source text redacted whole, the only text a story may cut |
| `WorkGiven+Now.swift` | The current work of other agents and helpers, from the same evidence and acknowledged rows as Ongoing work, optionally in one project |
| `WorkGiven.swift` | The same page of commissioned jobs and separate reply receipts for agent.jobs and the agent's room. |
<!-- END GENERATED BLUEPRINT -->

#### AgentWorkspace/AgentScreen

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AgentWorkspace/AgentScreen/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AgentWorkspace/AgentScreen/ -->
| File | Owns |
|---|---|
| `AgentScreen+BuildRooms.swift` | Render source and file rooms and bind their actions |
| `AgentScreen+CommsRooms.swift` | Render communication rooms and bind reads and actions |
| `AgentScreen+ContactRooms.swift` | Render contact and helper rooms and conversation tails |
| `AgentScreen+DeskRooms.swift` | Render Desk items and continue scoped work sections by their remaining owner identities |
| `AgentScreen+Doors.swift` | Which door a message was spoken through |
| `AgentScreen+Home.swift` | Render Home and acknowledge the readings it shows |
| `AgentScreen+Jobs.swift` | Read and render owner job progress |
| `AgentScreen+LifeRooms.swift` | Render Life rooms and bind their named actions |
| `AgentScreen+MacRoom.swift` | Read and render the Mac body room |
| `AgentScreen+Names.swift` | Persist workspace slugs and stable numbers, resolving item aliases once per page and retaining titles with their numbers |
| `AgentScreen+NamesRepair.swift` | Recover readable workspace names under the name book's lock |
| `AgentScreen+People.swift` | Read contact and helper state and render their delivery failures |
| `AgentScreen+Queue.swift` | Gather queue evidence and bind named workspace actions |
| `AgentScreen+Rooms.swift` | Route named rooms and resolve their bound actions |
| `AgentScreen+Senses.swift` | Read sensory coverage and recent evidence |
| `AgentScreen+Text.swift` | Shape shared room text and failure evidence |
| `AgentScreen+TextRooms.swift` | Render generic room text and bind stable action names for the visible page |
| `AgentScreen+Today.swift` | Home Today: the account since the previous verified message and the conversations that moved |
| `AgentScreen+TodayAccount.swift` | Home Today's one read of live decisions, results, trouble, reported session endings and the agent's own work across the last user message and local midnight |
| `AgentScreen+WebRooms.swift` | Render browser rooms and bind tab actions |
| `AgentScreen+Work.swift` | Scope and rank next moves and distinguish confirmed contact delivery from an awaited answer |
| `AgentScreen+WorkDelivery.swift` | Acknowledge exact work rows that reached model input |
| `AgentScreen+WorkEvidence.swift` | Check work owners, held receipts and, for the requested work page, where the other agents' sessions stand and what the newest worklog lines say |
| `AgentScreen+WorldChanges.swift` | Mark, compare and acknowledge world evidence, excluding Desk and full Home marks from both sides of the automatic glance |
| `AgentScreen+WorldGlance.swift` | Show Desk through ongoing work, compare other Home news and acknowledge work only on delivery |
| `AgentScreen+WorldRead.swift` | Read checked retained world projections and freshness |
| `AgentScreen.swift` | Resolve workspace targets to pages and bound actions |
| `AgentScreenPreview.swift` | Bind the workspace preview invocation and compose its glance and room text |
| `AgentScreenRooms+Agents.swift` | `AgentScreen`, `agentsTarget`, `delegationsRoom`: commissions and their checks apart from outgoing replies |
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
| `CallWords.swift` | `CallWords`: one call's declaration of whose words its answer holds, and the addresses, links and commands of its own that stand in someone else's words read this turn and not in the user's |
| `CanonicalToolNameDispatcher.swift` | Canonical tool names and their folded app action IDs |
| `DoorAdmissionError.swift` | Argument admission failure evidence |
| `DoorBoundCall.swift` | Held evidence from app action binding through settlement |
| `DoorOperations.swift` | Bound action outcomes in completion order by outer invocation, projected once per result and together on the first |
| `DoorPipeline+Approval.swift` | Call settlement, approval filing and replay resolution |
| `DoorPipeline+CanonicalDispatch.swift` | Route normalized calls through the originating door and distinguish unbound job requests from contact lookups |
| `DoorPipeline+Execution.swift` | Execution of the admitted effect and its outcome; a press on a page that would send, buy, delete or sign in comes back with its terms and is judged again with them |
| `DoorPipeline+Hand.swift` | Where a call meets the hand that stands before its verb: only the agent's own call does, never a card's replay, another's call or a call from inside that hand; the hand itself gets no decision and no reach, each act in it is decided as its own |
| `DoorPipeline+Judgment.swift` | Trust judgments, replay identity and the owner of a decision |
| `DoorPipeline+PeerTaint.swift` | Say whose words each answer holds, from its action's declaration and what the call read; the outermost answer carries the union, and an address, link or command that stands only in someone else's words is said there |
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
| `DoorStringOrList.swift` | String-or-list argument wire form |
| `MemoryRootArguments.swift` | Declared arguments shared by memory-root actions |
| `NonEmptyFields.swift` | A nonempty list of declared fields |
| `ReadOrder.swift` | The one ordering vocabulary of collection reads: in a field whose every choice is an ordering, each natural spelling of newest or oldest first reads as the field's own word for that direction |
| `ThingArgument.swift` | A field that takes a kind: its id, or the thing itself reduced to its id and what the agent saw of it |
| `ToolArguments.swift` | Admit and normalize tool arguments against their declared schemas |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Catalog

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Catalog/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Catalog/ -->
| File | Owns |
|---|---|
| `ActionAnswers.swift` | An action's line says its declared answer in at most 160 characters; a script observation names the fields it holds, the declared key first |
| `ActionCatalog.swift` | Checked executor names, descriptors and schemas |
| `ActionCatalogue.swift` | `ActionCatalogue`: every action, made when an ability or a sense changes and looked up by id, tool or page; the verbs a turn was served are laid over it |
| `ActionDescriptor.swift` | Bind checked argument shapes, descriptions and executors |
| `AppAction+Preview.swift` | Action-owned preview eligibility |
| `AppAction.swift` | Action declarations, folded gates, argument policy and effect receipts |
| `AppActions+AbilityGroup.swift` | Ability action declarations |
| `AppActions+AgentGroup.swift` | Agent action declarations |
| `AppActions+AgentPageVerbs.swift` | Owner page commands for Desk, memory, Graph, identity and helpers |
| `AppActions+BotGroup.swift` | Bot action declarations |
| `AppActions+BrowserGroup.swift` | Browser action declarations |
| `AppActions+CanvasCraft.swift` | pane.show guide topics for interaction, canvas, paths, kit, chart |
| `AppActions+ChatGroup.swift` | Chat action declarations |
| `AppActions+ChatHistoryGroup.swift` | ChatHistory action declarations |
| `AppActions+ComesToMind.swift` | What an ask is offered at its opening: what asks like it used and what the agent does most lately, and for an ask with nothing near it what `find` sets apart by likeness, with the way the last such ask went; only what the hand does not hold |
| `AppActions+CompositionCraft.swift` | pane.show guide topics for compositions, view |
| `AppActions+Contracts.swift` | Argument shapes, dependency flags and canonical live contracts |
| `AppActions+Declarations.swift` | Seed actions, owner schemas, fixed input and hot-action vocabulary |
| `AppActions+DeskGroup.swift` | Desk action declarations |
| `AppActions+Discovery.swift` | Guides, schema constraints, examples and scalar-list discovery |
| `AppActions+FaceAuthority.swift` | What a page's call does, answered from this catalog for the marks `PartFaces` puts on what it sends a renderer. It carries authority when it is an action the catalog does not know, an irreversible one, one the user owns or reaches, one that takes or writes a secret, stages an approval or moves money, and a `setting.set` on a setting the registry decides for the user (owner-only, on Trust, or carrying a decision check that is not the mind's own) or does not know. It only looks when it carries none and its action is a read whose capabilities are all reads, or a `pane.show` that opens a Make piece or the table, which a press may do as it opens any other place. It grants when its action declares so (`AppAction.grants`), is unknown, or sets such a setting. No answer when the catalog or the settings cannot be read |
| `AppActions+FilesGroup.swift` | Files action declarations |
| `AppActions+HomeGroup.swift` | Home action declarations |
| `AppActions+KeptParts.swift` | The turn's matched abilities and run evidence, or a bounded preview ordered by failure and recent use |
| `AppActions+Kinds.swift` | The kinds the app's own actions answer with, by name |
| `AppActions+MacGroup.swift` | Mac action declarations |
| `AppActions+MemoryGroup.swift` | Memory action declarations |
| `AppActions+MindGroup.swift` | Register app actions for the mind group |
| `AppActions+PaneContract.swift` | pane.show guide topics for reads, controls, until, work, placement, repair |
| `AppActions+PersonalAppsGroup.swift` | PersonalApps action declarations |
| `AppActions+PersonalityGroup.swift` | Personality action declarations |
| `AppActions+ProvidersConnectorsCapabilitiesVerbs.swift` | The verbs the rows of Providers, Connectors (Telegram, iPhone, agents) and Capabilities call that no other verb runs; each is a `connections` host verb running the code its row ran |
| `AppActions+QueueGroup.swift` | Queue action declarations |
| `AppActions+Ranking.swift` | One action and page ranking. Contact names follow their own session capabilities. Automatic suggestions need direct support or a standout match. The catalogue is the app's own English, so its filler words are English |
| `AppActions+SenseVerbs.swift` | Sense actions and their offered declarations |
| `AppActions+SettingsGroup.swift` | Settings action declarations |
| `AppActions+StudioGroup.swift` | Studio action declarations |
| `AppActions+TraceGroup.swift` | Trace action declarations including conversation and cutoff for kept calls |
| `AppActions+TrustSettingsVerbs.swift` | The verbs Trust's and Settings' rows call beyond `setting.set` and the existing backup, history and grant verbs: the Mac's own buttons, each the user's lever where it needs the user at the Mac |
| `AppActions+Unread.swift` | A field a program reads that no answer of the action has, named with its line and what the action does answer |
| `AppActions.swift` | The agent's actions by id, page and policy, read from the held catalogue |
| `NativeActionRoutes.swift` | `NativeActionRoutes`, `runNativeAction`, `swiftNativeActionRecords`; canonical native receipts |
| `NativeSkillRegistryActions.swift` | user-facing enable through `Parts`; `enableSkill` |
| `PartFaces+AuthoredPageDescriptions.swift` | Declared authored pages for discovery |
| `RecordQuestion.swift` | The agent's live notebook and two historical reads, with their own filters and groupings |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/ -->
| File | Owns |
|---|---|
| `ActDid+Call.swift` | What a call does, known from its binding before it runs, and what it did once its receipt is in: the receipt may only narrow it, and what nobody knows is left unsaid. `ActSaid` is both answers, made once at completion and written on the result, the receipt and the act's account |
| `ActThings+Ahead.swift` | The files a call names before it runs: the ones a file action is about to change (a folder it moves or puts away too), the literal files a command or script names, the command reading carried into dispatch, and the ones a call only reads or sends |
| `ActThings+Command.swift` | A command and its launch folder key one reading of the literal files and working folders, shared from the round through execution, the act's account and Make |
| `ActThings.swift` | What an act was about, read from its own arguments and result: the files it named with their revisions, a file in Make as the version it is, what it named that is not there, the pages it opened, and the session of another agent it read or wrote to and the web page it read, each as of when the act began; a listing or a search only finds, so it names no file it did not open; a command is about the files its words name and the ones that changed where it ran |
| `ActionContext.swift` | Admitted action context and dispatch ports |
| `ActionRuntime.swift` | Dispatcher dependencies and root-bound memory |
| `AnswerRoom.swift` | Turn answer budget and its turn part |
| `BodyDecidedRow+Words.swift` | Say a decision the agent made on its own as one sentence, and several of one kind as one more |
| `BodyDecidedRow.swift` | Record what kind of decision the agent made on its own, for whom, and how many times |
| `BodyDecisionRollups.swift` | File rolling decisions on one row per key, folding every active record of the key into it, and give settled rollups a new identity |
| `ChatToolDispatchTracer+ActAccount.swift` | The account of an act at completion: what it did and came to, what it was about, what it answered and its steps in order |
| `ChatToolDispatchTracer+BodyCall.swift` | A part the app asks for its value outside any act: what works leaves no act, anything else is recorded |
| `ChatToolDispatchTracer+Called.swift` | A landed call of one action kept whole as a value (`called`): its own arguments exactly, only when no redactor would alter them, its action takes and writes no secret, and they fit 16 KiB |
| `ChatToolDispatchTracer.swift` | One receipt for a call: an action and the tool it stands for, known before anything runs, are one act, and a call made to prepare it is its own; its no keeps owner, words and next step in the receipt, redacted |
| `ChatToolInvocation+ToolParts.swift` | Typed invocation values for dispatcher, program and observation calls |
| `ChatToolJSONRedaction.swift` | `ChatToolJSONRedaction`, `redactedResultJSON`: Redact before preview bounds. `redactedAnswer` hides every value under a credential's name; only where `find` and `ability.read` put an action's or ability's declared fields does the name stand with its description |
| `ChatToolOutcome+DispatchSettlement.swift` | `ChatToolOutcome`: Share exact classification; preserve effect and repair evidence. |
| `ChatToolSessionInjection.swift` | `ChatToolSessionInjection`: Caller input cannot verify identity. |
| `ProviderToolResultPage.swift` | Prepare redacted provider pages and exact pointers before retaining the results chosen for the request |
| `ProviderToolResultRecoveryStore+Paging.swift` | Checked paging, search, selection and continuation with a receipt lookup for unavailable output |
| `ProviderToolResultRecoveryStore+Pictures.swift` | Each tool picture, seen or unseen, kept by its ID beside the saved results and for as long, so any later turn can send it, and the screens a step showed the user |
| `ProviderToolResultRecoveryStore.swift` | Retained provider results, cache ownership and experience detail horizon |
| `RequestInteractionArgs.swift` | Declared arguments for `RequestInteractionArgs` |
| `ResultPage.swift` | What reading a retained result answers: its whole value, one page, the lines that match, or the chosen paths |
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
| `ReadPageArgs.swift` | A fresh URL or another find on this turn’s HTTP receipt |
| `ToolDispatcher+WebSearch.swift` | One web search: through SearXNG where an address is set, else a Chrome tab of the agent's own, or a handoff to Mac controls on a Mac with no Chrome |
| `WebSearchArgs.swift` | Declared arguments for `WebSearchArgs` |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/ChatHistory

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/ChatHistory/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/ChatHistory/ -->
| File | Owns |
|---|---|
| `ChatActions+Turn.swift` | Register turn reads, interaction and image actions |
| `ChatActions.swift` | Register workspace and chat history actions |
| `ChatHistoryAnswers.swift` | The saved message every chat read answers and takes, with who its words came from, and the search, the digest of a conversation and the coverage around it |
| `ConversationReader.swift` | Choose the human or agent conversation reader |
| `HumanConversationReader.swift` | Checked human transcript reads and opened views |
| `HumanConversationSnapshot.swift` | Transcript extent and delivery provenance |
| `ReadChatMessageArgs.swift` | Declared arguments for `ReadChatMessageArgs`, or the place a `history:` pointer names |
| `SearchChatHistoryArgs+Attribution.swift` | Match recorded speakers, delivery details and absent attribution |
| `SearchChatHistoryArgs.swift` | Declared arguments for `SearchChatHistoryArgs` |
| `ToolDispatcher+ChatHistoryMessage.swift` | Keep selected-transcript gaps explicit. |
| `ToolDispatcher+ChatHistoryMetadata.swift` | Session metadata and receipt coverage |
| `ToolDispatcher+ChatHistoryMoment.swift` | Open one settled moment whole: every saved row of its exchange, words and receipts in order, a page at a time and how many lines of the conversation do not read, from the live conversation or its archive, with who it came from as its line had it |
| `ToolDispatcher+ChatHistoryProjection.swift` | Project persisted messages and explicit receipts |
| `ToolDispatcher+ChatHistoryReadout.swift` | Page transcript hits with trust and coverage |
| `ToolDispatcher+ChatHistorySearch.swift` | Choose the messages a search may ask, then rank them by the words filed in the history index, all in one `HistoryPicture` and stopping when the search is stopped; receipts are opened and counted for the search that asks for them. Track row precedence only for conversations spanning files |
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
| `ToolDispatcher+AgentContacts.swift` | Discover and configure contacts, reading back to the last answer for a roster and the full history for a named connection |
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
| `DeskAnswers.swift` | The Desk item every Desk action answers and takes, with its links and attempts, and the read, list, archive and receipt around it |
| `DeskBlockedOnArgs.swift` | Declared arguments for `DeskBlockedOnArgs` |
| `DeskCloseArgs.swift` | Declared arguments for `DeskCloseArgs` |
| `DeskDeferArgs.swift` | Declared arguments for `DeskDeferArgs` |
| `DeskNagControlArgs.swift` | Declared arguments for `DeskNagControlArgs` |
| `DeskNoteArgs.swift` | A note on one Desk item |
| `DeskProgressFields.swift` | Declared arguments for `DeskProgressFields` |
| `DeskReadArgs.swift` | Declared arguments for `DeskReadArgs` |
| `DeskSetCadenceArgs.swift` | Declared arguments for `DeskSetCadenceArgs` |
| `DeskSetNotifyArgs.swift` | Declared arguments for `DeskSetNotifyArgs` |
| `DeskSetStatusArgs.swift` | Declared arguments for `DeskSetStatusArgs` |
| `DeskUpdateItemArgs.swift` | Declared arguments for `DeskUpdateItemArgs` |
| `DeskWaitArgs.swift` | Declared arguments for `DeskWaitArgs` |
| `DeskWaitReading.swift` | `DeskWaitReading`: what the agent says work waits for, read into one row that can arrive, or refused with the two honest moves, a wait on a contact bound to the newest open message of mine it is to answer, a wait on a person's letter or text by their address or number, and the one reading of whether a committed row is it |
| `DeskWorkLogArgs.swift` | Declared arguments for `DeskWorkLogArgs` |
| `ScheduleActions.swift` | Register scheduler actions and their private input shapes |
| `ToolDispatcher+DeskMutations.swift` | `ToolDispatcher`; raw mutation admission; checked waits and close |
| `ToolDispatcher+DeskNotifications.swift` | `ToolDispatcher`; stable scopes, mute windows, nag settlement |
| `ToolDispatcher+DeskRead.swift` | Canonical Desk paging with demand-driven text search and peer names |
| `ToolDispatcher+TableChange.swift` | Checked board edits and placement |
| `ToolDispatcher+TableRead.swift` | Table and piece reads with live facts |
| `ToolDispatcher+WorkspaceDesk.swift` | Page Desk records, search hits, children, notes and links |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Files

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Files/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Files/ -->
| File | Owns |
|---|---|
| `FileActions+FileContracts.swift` | Declared file read, metadata and mutation forms |
| `GitArgs.swift` | Declared arguments for `GitArgs` |
| `GitHub+API.swift` | One call's GitHub.com route, the active gh account or public GETs, and the lifetime of each request |
| `GitHub+Reading.swift` | Repository activity and one issue, pull request or commit, with authorship and gaps by source |
| `GitHub.swift` | Resolve a repository or thread, choose the account once, read or send through the door |
| `ProcessRun.swift` | `ProcessRun`: a command, a patch or a package run on this Mac, ended or still going; what a handed-over install or restart answers |
| `ShellArgs.swift` | Launch a command or follow its run in either shell, keeping the positional launch arguments first |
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
| `ToolDispatcher+FileReads.swift` | Admitted file reads and previews, marking the source of words, pixels and sound from another author |
| `ToolDispatcher+SubprocessWork.swift` | `SubprocessWork`, `settle`; one process owner; output/audit settlement |
| `ToolDispatcher+Takes.swift` | What the agent made and then opened to look at is kept in Make as a try: a read that showed a picture, a film or a sound that a command of this conversation wrote, with the text files that command named, or its words when it named none, and the read says which try it is |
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
| `BotEntry.swift` | The helper every helper action answers and takes: its job, timing, model, standing and checks; the list around it and the model choices |
| `BotEventFields.swift` | Declared arguments for `BotEventFields` |
| `BotIntervalFields.swift` | Declared arguments for `BotIntervalFields` |
| `BotLearnArgs.swift` | Helper learning action with the note length it asks for |
| `BotListArgs.swift` | Declared arguments for `BotListArgs` |
| `BotPauseArgs.swift` | Declared arguments for `BotPauseArgs` |
| `BotReply.swift` | The saved reply every helper reply action answers and takes, the page of them, the files it saved and a queued run |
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
| `ToolDispatcher+BotNotebook.swift` | Notes for a helper's notebook, refused only in a turn an untrusted agent steers; a note longer than asked is kept and the answer says so |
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
| `CodexImageRaster.swift` | Raster validation and the measured size and format on both routes |
| `CodexImageReference.swift` | Validated image reference for a Codex request |
| `ImageGenerateArgs.swift` | Declared arguments for `ImageGenerateArgs` |
| `ImageGenerationAdmission.swift` | Image-generation policy admission and prompt bounds |
| `ImageGenerationOutputFormat.swift` | Resolve image output formats |
| `ImageGenerationToolError.swift` | Typed image generation failures |
| `OpenAIImageGenerationRequest.swift` | OpenAI image-generation request options |
| `OpenAIImageGenerationResult.swift` | OpenAI image bytes and revised prompt |
| `PicturesMade.swift` | What an image run answers: the picture files, what became of each one asked for, and where they are in Make |
| `SwiftCodexImageGenerationClient.swift` | Isolate Codex image execution and retain produced images through Stop |
| `SwiftOpenAIImageGenerationClient.swift` | Admit declared OpenAI image routes and report per-item failures |
| `ToolDispatcher+ImageGeneration.swift` | Work-owned image generation and per-file settlement |
| `ToolDispatcher+MadePictures.swift` | What an image run made goes on the Make shelf through `make-generated`, a stopped or partly failed run's too, each picture with what it was made from; the answer says of each one asked for, when none was made too, whether it is on the shelf, kept only as its file, or not made |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Mac

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Mac/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Mac/ -->
| File | Owns |
|---|---|
| `ChatMacIntegrationToolBridge.swift` | Bind Mac integrations to the originating turn |
| `FourVerbPixelAttachment.swift` | Crop before deduplication; a picture retains its capture provenance; a requested picture ends in one `Verdict`: attached, unchanged or unavailable with its reason; an act's comparable pictures say where the picture changed (its nearest clear change from the act's point), or that it differs only faintly or not at all at the sampled resolution, and crop the picture to a clear change, as evidence, never verification |
| `MacActions+Act.swift` | One admitted Mac act and compound steps; an act or batch may name one of the app's windows by title |
| `MacActions+Builder.swift` | File, Git, shell, SwiftPM, install, restart and remote nodes |
| `MacActions+Controls.swift` | Clipboard, menus and Mac navigation |
| `MacActions+Perception.swift` | Screen capture, Mac reads (a look may name one of the app's windows by title), pointing, wait and activity |
| `MacActions+System.swift` | Location, volume and system information |
| `MacActions.swift` | Assemble Mac descriptors in their declared order |
| `MacCallScene.swift` | Invocation key for a held Mac scene |
| `MacNoArgs.swift` | Empty arguments for location and remote node listing |
| `MacVerbAnswers.swift` | What a look, an act, a wait, a point and a saved screenshot answer |
| `MacWireArgs.swift` | Shared dispatch adapters for checked Mac arguments |
| `SwiftToolDispatcherFourVerbLiveScene.swift` | Hold bounded visual motion and occlusion |
| `SwiftToolDispatcherFourVerbPerceptionSource.swift` | `SwiftToolDispatcherFourVerbPerceptionSource`; masked capture; visual recognition; live preview |
| `ToolDispatcher+ActivityQuery.swift` | `ToolDispatcher`: Bound reads by capture and origin gates. |
| `ToolDispatcher+DesktopPixels.swift` | `ToolDispatcher`, `desktopPixelsRequested` (an app, part or window asks for that window, not the desktop), `desktopPixels`: the primary screen as the user sees it, in one picture; settled saves |
| `ToolDispatcher+MacControlNeed.swift` | `ToolDispatcher`: `macControlCategoryNeedEnvelope`, `builderFullMacRequired`, `fileOpsNeedEnvelope` |
| `ToolDispatcher+MacIntegration.swift` | `ToolDispatcher`; declared integration admission; checked routes and maps |
| `ToolDispatcher+MacPoint.swift` | `mac.point`: in a turn the user began, ring one control or spot a look found, or one of the app's own controls by name, with a one-line label; nothing is clicked |
| `ToolDispatcher+MacVerbs.swift` | Execute the four admitted Mac verbs; an act's after is admitted as before, plus a plain text one judged on the act's window and quoted as the typed text when it holds text the call types; a step's until and within are admitted only together and a wait step is verb wait only; an act's deadline grows by the waits its steps declare; effects occurred only when input left the hand; a look, act or batch may name one of the app's windows by title |
| `ToolDispatcher+MapAnswers.swift` | A place in Maps, the places near one and a route between two, as the maps actions answer them |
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
| `MakeStudio+SaidWords.swift` | What the user said of a piece, with its words: a message sent with a version, an area or a moment held, in Make or in the conversation, leaves its pointer on the piece, and the words are read back from the conversation each time they are asked for, so one deleted there is gone here too; the files a version was made by, to read; and the tries a piece of work keeps that were never shown |
| `StudioActions+Studio.swift` | Register canon, journal, recall and shelf actions |
| `StudioActions.swift` | Register the Studio dream diary action |
| `StudioAnswers.swift` | What a journal write and a recall answer with, the canon with the proposals that wait on the agent, and a proposal decided |
| `StudioCanonArgs.swift` | Declared arguments for `StudioCanonArgs` |
| `StudioCanonChoices.swift` | The same open decisions in studio.canon, the agent's hour and the journal entries for each work |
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
| `StudioPiece+Change.swift` | What adding a piece to Make and changing one part of a piece answer with |
| `StudioRecallArgs.swift` | Declared arguments for `StudioRecallArgs` |
| `StudioReceptionFields.swift` | Declared arguments for `StudioReceptionFields` |
| `StudioRelationFields.swift` | Declared arguments for `StudioRelationFields` |
| `StudioShelfReadArgs.swift` | Declared arguments for `StudioShelfReadArgs` |
| `StudioShelfSetArgs.swift` | Declared arguments for `StudioShelfSetArgs` |
| `StudioShelfSlotFields.swift` | Declared arguments for `StudioShelfSlotFields` |
| `StudioStanceFields.swift` | Declared arguments for `StudioStanceFields` |
| `StudioWorkFields.swift` | Declared arguments for `StudioWorkFields` |
| `ToolDispatcher+PieceChange.swift` | One part of one piece put, crossed off or removed, whoever's hand it is: the table and a whiteboard through the canvas edits, a table's row or cell, a document's paragraph or mark, a film's place or sound and a view's settings and rows by their ids, a setting only on a control the view draws and only to what it takes, unless the view does not draw; the later act wins on that part only, and an answer says whose change it went over |
| `ToolDispatcher+PieceLeaves.swift` | A Make piece, or the table with its cards as they stand, written as the file asked for |
| `ToolDispatcher+Studio.swift` | `ToolDispatcher`; durable journal; derived failures |
| `ToolDispatcher+StudioCanon.swift` | `ToolDispatcher`, `impl_studio_canon`, `impl_studio_canon_resolve`; live-turn resolution |
<!-- END GENERATED BLUEPRINT -->

#### Cognition/Attention

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/Attention/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/Attention/ -->
| File | Owns |
|---|---|
| `Attended.swift` | The admitted members and their contributions to a thought or work hour |
| `AttentionState.swift` | Retain attention batches, crossings and returns |
| `AttentionStream.swift` | Deliver cognitive thoughts, returns and rest through the attention stream |
| `Happening+Words.swift` | Give a turn whose words the news that opened it carried |
| `MindStream+InHand.swift` | An hour of the agent's own given to the piece of work in hand, in its conversation, and counted as the hour it was |
| `MindStream+Night.swift` | Night and rest admission, cognition settlement and handoff; every night runs on the mind's own turn, whoever asked for it; its dreams reach the mind through the record, as the owed happenings their publication posts, never handed over in memory. |
| `MindStream+OwnPursuit.swift` | What a thought about a care says of its own thing: the open one and what it waits on, or the offer of a new one when the user has not refused one; and the one an hour goes back to |
| `MindStream+ReadQuestions.swift` | A thought compares the same checked passages at settlement and after reopening. Its terminal comparison releases the references and any redacted slices held only here. |
| `MindStream+ReturnTurn.swift` | Run one return batch as a turn where it was asked for, under the narrowest reach of what made it; what has no place left is told in the agent's own stream |
| `MindStream+Returns.swift` | Offer what is owed to a conversation in batches that share one destination, let go of what no longer stands and give every batch its one ending |
| `MindStream+Settlement.swift` | Thought claims and checked completion from live, steered and recovered turns. Only source words from the successful reads of a thought no untrusted voice steers reach open questions. |
| `MindStream+Thought.swift` | Thought admission and opening material. The mind notices, wanders, cares and rests; work runs in its own conversations. A dream is owed first and alone. Its thought opens only on its dreams, with no part offered, and asks what stays so the answer carries the dream into the lineage unsteered. |
| `MindStream+Work.swift` | What woke a piece of work, checked against its Desk item before its conversation opens on it |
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
| `AgentHostDirectory.swift` | `AgentHostDirectory`, `bridgeDiscoveryDirectory`, `peerDescriptorDirectory`, `installation.evidence`, `executables`, `discoveryWords`, `searchPaths`, `messagingPermissionsPath`, `messagingPermissionSyntax`, `worklog` |
| `AgentHostRow+Codex.swift` | Discover the signed Codex client inside the registered Desktop app |
| `AgentHostRow+SignedRelease.swift` | Keep an approved contact's program current across updates signed by the same vendor |
| `AgentRecipeStore+Schema.swift` | Writes require the exact Codable recipe shape. |
| `AgentRecipeStore.swift` | `AgentRecipeStore`, `Resources/agent-hosts.json`, `Resources/grok-routine.json`, `AgentHostDirectory.rows`, `AgentHostRow.A2A`, `recipe(for:)`, `load`, `recipe`, `launch`, `read`, `write`, `learn`; dry-run mode belongs to the explicit conversation operation; the catalog stands only while its folder and every recipe file have the stamps they were read at |
| `JSONEntrySplice.swift` |  |
| `MacOperationContext+AgentDriver.swift` | Driver binding and explicit Mac context for agent operations. |
| `RecipeEntry.swift` | One host's connection recipe as reading and writing it answer, and the shelf of them |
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
| `AgentContactRow+Words.swift` | An agent said plainly: what it is, whether we can reach each other and what to press when we can't, and the opened row's route, proof and times |
| `AgentContactRow.swift` | Shared contact health and per-door grants |
| `AgentDiscoveryOffer.swift` | Retain and update checked peer discovery offers |
| `AgentDiscoverySession.swift` | `AgentDiscoveryCandidate`, `AgentDiscoverySession`, `app.installed`; nothing is connected before setup is finished |
| `AgentLocalHealth.swift` | Each contact's exact local health evidence, one kept value |
| `AgentPeerContact.swift` | Saved contact identity, routes, session capabilities, Trust switches and connection evidence |
| `AgentPeerContactState.swift` | Contact connection state and its user-facing meaning. |
| `AgentPeerCredentials.swift` | Checked peer credential lookup, readiness and dedicated credential binding. A pass over the contacts asks the Keychain once when each key was saved and reads only a key saved since the one in hand |
| `AgentPeerDiscovery.swift` | `AgentPeerDiscovery`, `probe`, `Launch`, `agentProgramLaunch` |
| `AgentPeerPolicy.swift` | `AgentPeerPolicy`, `peerFailure`, `peerAuthorizeInterface` |
| `AgentPeerStore+ConnectionEvidence.swift` | Connection challenge, round-trip proof, availability and evidence repair writes. |
| `AgentPeerStore+Crossing.swift` | The people a copy carries: who each contact is and how it is reached, without what this Mac approved, proved or trusts; and taking in those a copy brought, each asking for its own sign-in when first needed |
| `AgentPeerStore+Relinks.swift` | Ordered contact identity relinking and retired conversation links. |
| `AgentPeerStore.swift` | Checked contact persistence, one held roster that stands only while the contacts file and the recipe files behind it have the stamps they were read at, route edits, Table and Trust switches, and turn summaries using the recipes that validated the contacts |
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
| `DesktopChatRoute+Reading.swift` | Bind a sent message to the chat it went to and read the answer that follows its own row. |
| `DesktopChatRoute+ThreadMemory.swift` | Opening-message identity retained per desktop contact and thread. |
| `DesktopChatRoute+Window.swift` | Active AX window, thread, composer, input and reply observation; typing and Return go to the chat window from its seat. |
| `DesktopChatRoute.swift` | Desktop send and read admission with exact-return certainty and settlement. |
| `DesktopComposer.swift` | The compiled desktop routes' shared step failure and exact composer read. |
| `DesktopConversationTools.swift` | Verified desktop courier tool dispatch and send evidence. |
| `DesktopLane.swift` | Desktop ticket ownership, user priority and safe keyboard handover. |
| `DesktopRouteObservation.swift` | Sendable observation owns locked wake state; AX and workspace events wake cancellable desktop waits. |
| `GrokBotConnection.swift` | `Resources/abilities/grok-bot-setup.js`, `Parts.call`; Uncertain setup never authorizes resend. |
| `GrokBotRoute.swift` | Grok send route and retained waiter handoff with cancellation and uncertain-send settlement. |
| `GrokInboundReply.swift` | `TurnAdmission.admittedRun`, `settle`; Claim and retain handovers through actual exit. |
| `GrokRequestStore.swift` | Durable Grok request admission, reply retention, recovery and pruning; a receipt is kept while the conversation that asked still lacks its answer |
<!-- END GENERATED BLUEPRINT -->

#### Conversations/Transcripts

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Conversations/Transcripts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Conversations/Transcripts/ -->
| File | Owns |
|---|---|
| `ChatExport.swift` | Render conversation and message Markdown exports, each shown view as its title, time and text or table |
| `ChatMessage.swift` | Checked transcript codec and shared chat protocol conformances |
| `ChatMessageMetadata+Tags.swift` | Stored tags for setup, transcript and turn failure |
| `ChatSecretRedactor.swift` | `ChatSecretRedactor` typealias |
| `ChatSessionDirective.swift` | `ChatSessionDirective.recordURL`. |
| `ChatSessionIndexReconciler.swift` | `ChatSessionIndexReconciler` actor; `reconcile` selects repairs and commits through ChatSessionIndexFile |
| `ChatShellConversationRow.swift` | Project conversation titles, previews, sorting and room classification |
| `ChatShellEnvelope.swift` | Project message provenance and bridge routing metadata |
| `ChatShellOpeningLine.swift` | Read and cache revision-keyed opening speech and last turns |
| `ChatStreamingTailBox.swift` | Live streaming tail and its settled content |
| `ChatTranscriptDidChange.swift` | Typed transcript invalidation notification |
| `ChatTranscriptEvidenceRendering+Call.swift` | One earlier call in history: the agent's own words for the step, what it asked and what came back in brief, the smallest facts whole, then the longest words, clipped with their full length named, and a count of what was left out |
| `ChatTranscriptEvidenceRendering+Script.swift` | Keeps a script’s return without undo cues, naming the original length when clipped |
| `ChatTranscriptEvidenceRendering+Whose.swift` | Whose words an earlier call read, from its receipt; a row saved before that was kept says what its action declares, and a script or ability that never knew says not recorded |
| `ChatTranscriptEvidenceRendering+Work.swift` | `Work` folds proved changes, reads, failures, missing evidence and steps never started into the line that opens a settled moment |
| `ChatTranscriptEvidenceRendering.swift` | An earlier call in history: the agent's own words for the step, what it asked, what came back (clipped, its full length named) and the receipt's facts; what steered it and whose words it read stay marked |
| `ChatTranscriptToolMessageKind.swift` | `ChatTranscriptToolMessageKind` enum; `pendingApprovalID`, `pendingApprovalReason` |
| `ChatTurnCompleted.swift` | Typed terminal-turn notification |
| `ConversationSubject.swift` | What a conversation is about now, said by the after-turn judgment and kept as its title unless someone named it |
| `NativeAgentEngine+OpenWords.swift` | What a conversation shows of its own open things: the row of the thing some words stand for, as its page draws it, and which of its changes the undo still holds, with the user's press that takes back exactly the one it names |
| `OutReadout.swift` | `OutReadout`: what is out right now, the Desk's own reading and the messages still waiting for an answer watched together, with their reading state, and the one line of it the Mac face shows as presence, with the place its words were said |
| `PhonePositions.swift` | `PhonePositions`: where the phone finds things in one revision of a conversation, worked out once for that revision: the rows it shows and the print of the saved lines each is drawn from, the place the newest line that does not read is told at, and the cards. The rows someone names open only those rows |
| `ReceiptSteps.swift` | `ReceiptSteps` matches each receipt to its numbered request, keeps the proof in a bounded operation row and reads the same outcomes for history and the window |
| `ReturnedWords.swift` | The message that opened a return, saved by identity in its batch. For unbound deliveries read the step at reservation. Only the surviving message supplies words. |
| `TranscriptAttachmentPreview+Path.swift` | The small picture a thing sent to the phone carries, drawn from its saved file as `Sight` first sees it |
| `TranscriptAttachmentPreviews.swift` | Prepare and cache the phone's attachment thumbnails |
| `TranscriptChanges.swift` | `TranscriptChanges`: what a saved step left changed, read from its own receipt and named by the thing the action works on: a file, a Desk item, a setting's old and new value and the page that draws its row, a message, a memory, an ability; a read, a preview, a change to nothing and an act that names no such thing leave none; a refused or failed act stands as left undone; one an undo ended says how, from its own row (`UndoEnding`) |
| `TranscriptExtent.swift` | `TranscriptExtent`: how many of a conversation's newest messages a page shows, reaching back to the ones it was already showing |
| `TranscriptReadout+Attachments.swift` | Attach prepared previews to the phone's transcript groups and cards |
| `TranscriptReadout.swift` | Transcript/card structures and page-bounded inline mounts |
| `TranscriptRowFace+Mac.swift` | A saved row's face for the Mac and the phone: whose it is and its words, or what a step left changed |
| `TranscriptsFacade+Reading.swift` | Read Chat counts, folds and saved cards together without publishing a display or decoding thumbnails for text, single saved messages without opening the rest, and one saved row as the agent is told it with whoever else wrote it |
| `TranscriptsFacade+SessionMutations.swift` | Canonical session creation, archive and generation-checked clearing, the window's picture of a conversation going with it |
| `TranscriptsFacade+Sittings.swift` | The sittings of a conversation, split where the page draws a time after an hour of quiet and read from what is held of each row: the first message with words in it, the user's first words, or the first said when they said none, and the rows whose pictures were made in it, the only ones opened |
| `TranscriptsFacade+Stretches.swift` | The stretches of a conversation a window asks for away from its newest rows: found by row or by place in the whole of it as it stands, never cut inside a run of steps, those that meet made one, each with where it begins; only their rows are opened |
| `TranscriptsFacade.swift` | Share live row merging between the display and independent Chat reads, with how far back each shown conversation has been asked for, so a later read of it reaches as far; the newest things the agent said to the user in any of them, each once it is whole, told with the list; a session list read asks the body to let go of conversations past their time, one asking at a time |
| `UndoEndings+Steps.swift` | Each inverse travels to its own transcript step, resolved by opaque receipt within this root, including the interval before its row commits |
| `UndoEndings.swift` | `UndoEndings`: the one writer of how an undo ended onto the saved row of the change it took back, found by the receipt that change is drawn with: unconfirmed before the undo runs, so one cut short says so, then taken back, or as it was when nothing was written; a change whose row is not saved yet (undone in the script that made it) gets its ending as that row is saved, and it waits in memory until the append that carries it has committed; a row that cannot be written says so to its caller, and the undo does not run |
| `UndoState.swift` | Live owner checks shared by a change's line, its press and a named undo through the door |
<!-- END GENERATED BLUEPRINT -->

#### Engine

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Engine/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Engine/ -->
| File | Owns |
|---|---|
| `AgentVoice.swift` | Agent name grammar and lock-protected live voice shared across presentation surfaces |
| `AppRelaunch.swift` | Wait for exit before relaunch, opening behind a window that still stands so it keeps the keys; request quit when the originating turn settles or stalls. |
| `BodyField+Rooms.swift` | Room-facing console and application snapshot and the body's four-hour window history |
| `BodyField.swift` | Gated body joints, one sample for a turn's reading and the turn-free room when the room may have it, structural wakes and daily front-app and place happenings |
| `BodyNerve.swift` | `BodyNerve`: each beat re-reads the body, and a newly felt deviation becomes a somatic signal |
| `ChatUpdateNote.swift` | On a version change, one note for the agent with the latest release first and the full notes in reach |
| `EngineDaySense.swift` | Clock-driven day perception with authorized calendar titles, posted once per local day as a world happening |
| `HeldOpenings.swift` | `HeldOpenings`: one opening held for each conversation someone is writing in, from their first key or first sound at any door. It brings the conversation to now, has the moment's reads stand ready, opens the way to the provider and finds memories for the words as they settle, each kept by its own owner, so the turn takes them up and does again only what the final words changed. It records nothing, acts on nothing and says nothing (what the words name is told only to the window they are written in, by `NamedThing`), and ends when the draft is gone or its conversation is sent to, cleared or archived |
| `HostVerbEffect.swift` | Host action effect prepared by its owner |
| `MacAssistantParts.swift` | Admit local assistant parts |
| `MacSleep.swift` | The Mac going to sleep: open model requests end as offline, the goodbye goes out and only then is the Mac let go; at wake what waited goes on |
| `MindLifetime.swift` | `MindLifetime`: the body's one mind, absent until setup; one serial owner of start, reset and close |
| `NamedThing.swift` | `NamedThing`: what the user's words name while they write, told only to the window they write in: an agent, a made piece, an open Desk item or a file open in a view, met by its own name said whole. One thing named is read as it stands now (`NativeAgentEngine.named(in:)`); two, or none, is nothing |
| `NativeAgentEngine+Composition.swift` | Root-bound ports route typed matters and hold automatic Doctor admission through the snapshot save |
| `NativeAgentEngine+Launch.swift` | Ordered process admission, resident startup and launch reconciliation |
| `NativeAgentEngine+LaunchSeeds.swift` | Install, follow and retire bundled ability seeds |
| `NativeAgentEngine+Persona.swift` | Resolve the Mac and Telegram persona command from the held documents |
| `NativeAgentEngine+Quit.swift` | Close admission and drain turn, producer and resident settlement, naming each owner it waits on |
| `NativeAgentEngine+ResidentRefresh.swift` | `NativeAgentEngine`; Defer mind/context reload until admitted turns settle; the first look for other agents runs as setup completes |
| `NativeAgentEngine+Tools.swift` | Construct and serve scoped engine app doors; what the body asks through one with no turn behind it is marked as its own doing |
| `NativeAgentEngine.swift` | Root composition, including the helper scheduler’s access to the resident attention router |
| `NativeAgentEnginePorts.swift` | Mac app ports supplied at engine construction |
| `UserFacingError+EngineRoute.swift` | Plain failure remedies and full-width POSIX error interpretation |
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
| `FaceActRouter+Capture.swift` | Finite native capture reads, the Make shelf read again for a piece about to open, and checked Diagnostics run presentations |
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
| `NativeAgentEngine+Decided.swift` | What the approval's own record says after an act that answers it, from the Mac or the phone, first answer and Check alike: the decision is recorded as the user asked, or another one stands and is told in the record's words, or it still waits once the act is no longer running, or neither when the record could not be read; the work it allows is told in the record's words and never decides whether the answer was taken |
| `NativeAgentEngine+Desk.swift` | Admit new user Desk tasks and start their carrying jobs |
| `NativeAgentEngine+InHand.swift` | What the user held as they sent (`InHand`) made into the one sentence the agent is told, once, before the message is saved: looked up first in the conversation's saved, shown and live messages, so what was cleared, replaced or removed is sent without its words and the line says so; secrets taken out of the whole before the line and the quotation are cut from it; whose message and when with its pointer, and the words, or a thing's names and addresses, framed as what the user points at and never a request, with the page of the open thing they stand for, or a Desk item's question, by the item's address, as what the user is answering, the item and the waiting list read again so one that closed, changed or is an approval's now is said to be so; a piece in Make is checked on its shelf and a linked file on its message, and named by its one name, ref and version, with whether its file is there, which version is newest and the cell, row or card pointed at; an area held on a picture or a movie is told as its crop, with the file it is in kept for the turn to draw it from; a chart reading by its drawing and time or its original table cell, what the phone points at comes by message and block or by message and attachment together and is found here; a thing from outside, another app's words, what was under the pointer, a notification without a message or what a message hands over from others, is looked up nowhere, quoted with the app and window it came from. `InHand.recorded` is the one reader of what a saved message was told |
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
| `DeskFacade.swift` | Publish checked Desk board revisions and live updates; the face is told of each it did not itself ask for (`facePage`); a change of what waits on the user reads only the overview again |
| `InboxFacade.swift` | Read the Inbox rows ForPerson holds and own the Inbox page's change reader |
| `MacIntegrationFacade.swift` | Publish the checked grants and whether Mail can be read |
| `MemoryFacade.swift` | Canonical memory projections; committed column-region observations and checked graph reads through LatestRead |
| `NativeAgentEngine+ProviderSettings.swift` | Save a provider group's selection or a provider's key and republish routing to sessions, cognition and the phone |
| `PersonaFacade.swift` | Checked profile and document publication with independent save/read outcomes; the documents are read from and saved to mind |
| `ProviderChoices.swift` | Provider catalogs and shared descriptor, auth and reasoning conversion |
| `ProvidersFacade+Accounts.swift` | Checked account contracts, inheritance and committed routing publication |
| `ProvidersFacade+Adoption.swift` | Transactional Chat adoption preserving intentional overrides and pending edits |
| `ProvidersFacade+Kinds.swift` | `ProviderEntry`: one AI account as the provider actions answer and take it; the account list and a connection test's answers |
| `ProvidersFacade+PlanUse.swift` | Read the accounts on opening Providers or the one named in a usage question, without opening a model session |
| `ProvidersFacade+Probe.swift` | `ProvidersFacade`, `clearProvider`; Native probes and matched credential verification |
| `ProvidersFacade.swift` | Publish checked session controls and observed usage when routing, helper settings or the provider receipt changes |
| `SensesFacade.swift` | `SensesFacade`: the work pane's sense view, current against the senses as last read, refreshed by their owners |
| `ToolCatalogStatus.swift` | Tool availability and status words |
| `ToolsFacade+CapabilityActions.swift` | Mac actions and browser previews use canonical routes; a Mac action publishes its receipt |
| `ToolsFacade.swift` | Read and publish tool catalogs, authored tools and action receipts, and the user's own press run through the one door with their authority (`personTap`) |
| `TrustFacade.swift` | Checked policy, audit and capability publication through canonical mutation owners |
<!-- END GENERATED BLUEPRINT -->

#### Face/Projections

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Face/Projections/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Face/Projections/ -->
| File | Owns |
|---|---|
| `ClockFeedState.swift` | Current clock rows or clock-read failure |
| `ContextReceiptProjection.swift` | Context receipt from the recorded request and its model window, independent of composer refresh |
| `CountsFeedProjection.swift` | `CountsFeedProjection`: off-main assembly of the waiting list, Today's newest news, what is still out, panel freshness and statuses, comparison and feed publication |
| `CountsStatusProjection.swift` | `CountsStatusProjection`: ordered off-main health, capture, download and toast values, plus phone page invalidation |
| `DeskActivityPresentation.swift` | Desk availability, movement and expiry; one evidence per item from all of its jobs: a question first, then movement, a wait, an unjudged ending |
| `DeskBoardRead.swift` | Checked Desk snapshot, what waits on the user as it stood, and independent source failures |
| `DeskPagePresentation.swift` | Desk page snapshots, measured activity, parking and next state deadline; stuck-reason words |
| `EngineFaceCognitionProjection.swift` | Frozen Observatory detail becomes finished controls, sections, body signals and provenance rows |
| `EngineFaceContextProjection.swift` | Connection-held context summary rows; saved disclosure belongs to the document demand |
| `EngineFaceMacControlProjection.swift` | Driver and Trust events publish the canonical Mac-control presentation |
| `EngineFaceMindProjection.swift` | Independently held memory, cognition and event-driven context health presentations |
| `EngineFaceProjection.swift` | Body owner observations assemble finished Shared presentations off main, without consulting face slots |
| `EngineFaceThreadProjection.swift` | Finished contact rooms, the stretches of one a window asks for with how many messages stand before each, each message with the views shown in it and each of ours with its standing, a room that cannot be read saying so alone, helper history and record-bound Stop/resend commands |
| `EngineFaceWorkProjection.swift` | Finished Desk details, the Make shelf with each piece under its one name (read again before a piece is opened, `prepareMake`, a failed reading said by the shelf itself), one version's grants (watched, or answered once for a small picture), which piece and version a shown file is (`findMade`) and posted again only when its file changed, and version-bound Sense presentations from body owners |
| `NamedRow.swift` | Look up exact or named rows and report stale selections |
| `OtherRunningChats.swift` | Read concurrent work in other conversation rooms |
| `PanelFreshnessOwner.swift` | `PanelFreshnessOwner`: canonical panel receipts, ordered refresh admission and off-main face publication |
| `PresentationFaces.swift` | Root-scoped authored copy from frozen inputs; each copy key posts its finished snapshot to the face feed |
| `PresentationValues.swift` | Display-string truncation |
| `ProviderFaceProjection.swift` | Publish prepared composer controls in order, rebuilding off main only for changed provider or catalog inputs |
| `RuntimeReadError.swift` | `RuntimeReadError`: unreadable feed detail shared by checked runtime readers |
| `RuntimeReadProjection.swift` | Checked activity and the last observed input against the window of the model that ran |
| `RuntimeReadouts+Configuration.swift` | `RuntimeReadouts.Configuration`; Checked search and routing configuration reads |
| `RuntimeReadouts+Feeds.swift` | Run history, browser status and bounded evidence tails |
| `RuntimeSummaryModels.swift` | `KernelGuardrail`, `AutonomyKernelSummary`; Policy-only summaries |
| `SessionFaceProjection.swift` | Publish changed rows, ordered session lists, navigation and active searches together from each session snapshot |
| `SettingsFeedProjection.swift` | Ordered settings-group admission, off-main projection and equal-value suppression |
| `TodayConversations.swift` | Read revision-aware Today transcript and contact evidence |
| `TodayDay.swift` | `TodayDay`: the calendar agenda and open reminders the user lets the agent read, with the next change in either |
| `TodayDreamDigest.swift` | Read the latest dream title and mood |
| `TodayEndings.swift` | `TodayEndings`: the other agents' sessions that ended while the user was away from this Mac, the agent's own jobs left out; one stands until the user has seen it, its session goes on, or until the day after it ended is over |
| `TodayReadout+Seen.swift` | What the user saw on the card or a finished piece shown in Today leaves the news: the matters behind each row they saw, and an agent's ending; a row that has changed since they saw it stays |
| `TodayReadout.swift` | Observe, coalesce and publish Today source changes, and tell the counts Today's newest news |
| `TodaySource+News.swift` | What the user doesn't know yet: the matters `ForPerson` holds as news, those that finish something asked for in a conversation apart from the rest, one row for each conversation, its newest leading, with the matters each row stands for; only the rows held are put into words |
| `TodaySource+Own.swift` | My day opens the version chosen, the outputs named by the work, or the exchange that left a finding. Each missing piece speaks for itself. |
| `TodaySource+Piece.swift` | A finished Make choice on work the user continued, its exact read, the one completion matter and its place in What changed |
| `TodaySource.swift` | Read Today sources with their gaps: the user's day with what they said they'd do, what they are counting on with what ended or broke it, and the agent's own day; what waits on the user is the waiting list's own section |
| `TodayWords.swift` | Text as one line: markup out, and separate lines each ending as a sentence unless the next one carries it on |
| `TurnCardReadout.swift` | `TurnCardReadout`; Off-main lifecycle and canonical approval projection |
| `TurnFaceProjection+Record.swift` | Each posted turn face folded into its turn's `TurnRecord` with the lifecycle owner's clock (each conversation's shown turn and the newest 32 turns kept), a turn's record settled at its canonical settlement (its terminal trace persisted), when its conversation's lifecycle leaves or moves to another turn, or when the conversation goes, and each move told once as `TurnRecord.Moved` with the signals of the parts that moved; a settlement with no record is still told as an end |
| `TurnFaceProjection.swift` | `TurnFaceProjection`: off-main finished turn faces, ordered from canonical owners, each made again only when its own conversation's reading moved, each posted face also folded into its turn's record |
| `TurnRecord.swift` | `TurnRecord`: one turn's record as a view reads it (its steps gathered by their stable ids across every face of the turn, each with the agent's own title when it named the step, with the outcomes their receipts gave and when each was first seen finished, the newest 50 kept and at least as many earlier as it saw counted, the ids it let go bounded to as many as it keeps, what is answering, its clock from the lifecycle owner, when the record last moved), settled when the turn ends, and the one message (`Moved`) that says which of its parts moved (`turn.step`) and whether it ended |
| `TurnRecordEntry.swift` | `TurnRecordEntry`: a turn's record as turn.record answers it (`TurnReading`), its steps numbered with the outcomes their receipts gave |
| `WhatIsOut.swift` | `WhatIsOut`: what the agent said it would do or handed to someone and that is still open: each with the words and turn it was said in, how it stands and when it is next due, and the one piece of work in hand, read from the Desk, its jobs and the messages still waiting for an answer |
| `WorkOverviewRead+Today.swift` | Select Today's conversations |
| `WorkOverviewRead.swift` | `WorkOverviewRead`, `project`, `row`, `text`; what the user has to decide, with its question first, and the agent's jobs at work |
<!-- END GENERATED BLUEPRINT -->

#### Interactions

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Interactions/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Interactions/ -->
| File | Owns |
|---|---|
| `ApprovalCard.swift` | `ApprovalCard`: one card that asks the user, as the actions that raise, answer or decline it say it and take it |
| `InlineCardModel.swift` | Inline card state, choices and control values, and its words: one paragraph for what a yes does and takes, a line for each sense macOS gates (rows of their own where the card is drawn), one for how long it lasts and what not now means |
| `InlineCards.swift` | Inline card projection from canonical state, controls and outcomes. |
| `InlineInteraction+Asked.swift` | What a card asks: a grant is everything a yes would hold, each macOS permission by its owner's one name, reading and changing told apart only where they are granted apart; a choice is its question and options, and its own scheduled work |
| `InlineInteractionCoordinator+ChatLifecycle.swift` | `InlineInteractionCoordinator`; Verify control effects. |
| `InlineInteractionCoordinator+Continuation.swift` | Claim before replay; settle after Stop; a continuation the app closed during is left waiting with its retry, never run again by itself; one it closed before is claimed at the next start, unless the turn that raised it resumes; a follow-up that did not finish or reach whoever asked says so on the card. |
| `InlineInteractionCoordinator+Grants.swift` | What a permission card reads back from macOS: a row for each sense, dark until it opens, then what came in through it or where it would come from, one that also needs Full Mac saying so; and when every one asked for has had its answer |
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
| `NativeAgentWidgetSnapshot.swift` | Shared widget wire and stale-activity interpretation; compiled directly into the widget extension |
| `WorkStatusPublication.swift` | The embedded Mac widget follows the Desk and the agent's name, publishing changes to status or its expiry |
<!-- END GENERATED BLUEPRINT -->

#### Memory

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Memory/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Memory/ -->
| File | Owns |
|---|---|
| `GraphUpkeepOwner.swift` | One owner holds reviewed orphan identities and consumes their Apply token exactly once |
| `KnowHow+Hands.swift` | A hand is measured as a lesson is: how often the act it stands before still failed the way it is about, or by the hand's own fault, against the same act made without one; and which lessons a standing hand carries, so they are not told beside the act |
| `KnowHow+Miss.swift` | The one reading of a call that did not go through: its act, its code and what was written in it, for the door's own call, a batch's steps and a script's inner calls alike; what waits for the person, is theirs to decide, was held, was not offered or was a preview is none. The act's record, a hand's offer and the lesson told after a failure all read it here |
| `KnowHow+Proof.swift` | Whether a lesson earns its place: how often the act it is about still failed that way on the agent's next attempt once the lesson had come, apart from the acts a hand answered, against the same kind of attempt where no lesson about that failure had: a next try after that failure against such tries, a turn's first against first ones. The failure that brought the lesson never counts against it, and with no attempt after it nothing is known; new words for it start their own count. It fell, it did not after enough tries to show it, or it is not known yet, as it stays until the tries without it hold that failure at least once; the agent decides what becomes of it |
| `KnowHow.swift` | What the agent learned about doing something belongs to the act it names, in its words or else in the evidence it came from; the night is shown the lessons it may read on the acts that surprised it, those about a failure met again first, each with how it has done since and the hand that carries it, then the hands that stand before those acts with how they do, and each lesson it was shown whole under a key of that night bound to that text |
| `MemorySearchReading.swift` | One memory search's checked reply, independent of later snapshot publication |
| `MindMemoryJudgment+Acts.swift` | A completed act as the after-turn reading is given it: what it was about, what it did and came to, what it was asked and what stands in its outcome, the shortest facts whole and the longest cut with their length named; its completion number names the receipt |
| `MindMemoryJudgment+Counted.swift` | One question to the agent's own model: which of a few open things does what came in end or break, and in which of its words; an answer whose words do not stand there is no answer |
| `MindMemoryJudgment+DigestEvidence.swift` | Redact, shape and budget the bounded judgment evidence packet |
| `MindMemoryJudgment+Interpretation.swift` | Run the selected after-turn digest and retain its checked answer |
| `MindMemoryJudgment+Promises.swift` | Group promises against checked open Desk items |
| `MindMemoryJudgment+Validation.swift` | Check each returned after-turn part, and the memories the reply is said to stand on, against its evidence |
| `MindMemoryJudgment.swift` | Resolve judgment routes, invoke the provider and map failures |
| `QuietGoals.swift` | The goals no turn has touched in three weeks, shown to the night under a key bound to their text; the agent's own answer lets one stand, which counts as touching it, or ends it in the agent's own words, and one it does not answer stays as it is |
<!-- END GENERATED BLUEPRINT -->

#### Parts/HostBindings

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Parts/HostBindings/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Parts/HostBindings/ -->
| File | Owns |
|---|---|
| `OwnedProgramExecution+MacOperation.swift` | Mac operation context from the held execution |
| `SecretRedactor.swift` | Insert and redact known secret forms in complete values |
| `SecretStream.swift` | Preserve redaction and UTF-8 boundaries across transport chunks |
| `SetsOffJudge.swift` | `SetsOffJudge`: the one question put to the agent's own model about what a step sets off (nothing, sends, buys, deletes, signs in, cannot tell), asked where a page is pressed and by `mac.carry` for a window |
| `ToolHost.swift` | Admitted primitive and nested app-call host; a file an app script carries passes the check a reply's file passes |
| `ToolPrimitiveBroker+AX.swift` | Authorized accessibility reads |
| `ToolPrimitiveBroker+Arrivals.swift` | Held input and waiters |
| `ToolPrimitiveBroker+Connections.swift` | Socket and listener lifecycle |
| `ToolPrimitiveBroker+Fetch.swift` | Fetch transport and receipts |
| `ToolPrimitiveBroker+HTTPWire.swift` | HTTP, upgrade and event framing |
| `ToolPrimitiveBroker+Model.swift` | Nested model calls and their effects: the turn's own model, at the lighter effort a part asks for where the model offers one, with the pictures a part hands it; `sets_off` puts the one question about what a step sets off |
| `ToolPrimitiveBroker+Programs.swift` | Owned subprocess lifecycle; a program that would not end is read from its process group until it is gone |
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
| `ICloudIncomingTurnForwarder+Delivery.swift` | How a phone's turn ends for the phone: its saved answer, an ending in words, or no words at all |
| `ICloudIncomingTurnForwarder.swift` | Signed phone turn admission, handoff control, session and attachment preparation. |
| `ICloudIncomingTurnPort.swift` | Incoming phone turn engine port: resident chat, helper execution, presentation and control handoff |
| `ICloudIncomingVerifier.swift` | One phone message checked against the pairing secret it must be signed with |
| `ICloudPhoneCall.swift` | Signed bridge message and admitted phone route identity. |
| `ICloudPhoneRoute.swift` | Admitted signed phone route and exact reply destination. |
| `PhoneArrivalOrder.swift` | Phone messages of one conversation start in the order they were pressed; no conversation waits for another |
| `PhoneReceipts.swift` | `PhoneReceipts`: what became of everything sent to and heard from a phone, one saved row for each message or alert, found by its own names (`RowStore`); the earlier file of all of them is taken over whole, every line in its order |
| `iCloudBridge+ChatAdmission.swift` | Signed phone chat admission, reply bindings, the turn that read a joined message, recovery and settlement. |
| `iCloudBridge+ChatRecord.swift` | `ChatRecord`: how one message between the agent and the phone stands, kept in `Asked`; what it says goes when its time is over, and its signed digest stays, so a repeat is still known for what it is |
| `iCloudBridge+Connection.swift` | Checked CloudKit/account setup; a push, a wake and a regained network read the conversation at once; a phone's own signed word says it is looking. |
| `iCloudBridge+DeliveryReceipts.swift` | Signed phone receipts accept their matter's phone obligation at arrival; what each send and arrival says of itself to `PhoneReceipts` |
| `iCloudBridge+Pairing.swift` | Exact-item reconciliation gates signing; account claims and phone connection facts. |
| `iCloudBridge+Publication.swift` | Pairing-bound canonical status/catalog groups, presence, the goodbye before sleep or quit, and progress. |
| `iCloudBridge+Receiving.swift` | What a phone's letter does here, how a taken message is delivered to its turn, the beat that settles what is still owed, and what each read of the conversation says about the link |
| `iCloudBridge+ReplyDelivery.swift` | Observed acceptance, retained signed recovery and stable control and reply identities. |
| `iCloudBridge+Senses.swift` | What a phone's own record says of its senses: each reading not known yet kept in the order it was taken, so the morning's first movement stays, and the newest of a sense told to the agent when it changed, with its age when it is old |
| `iCloudBridge+SessionDelivery.swift` | A turn bound to a phone's route settles its saved answer when it ends; its words reach the phone through the conversation |
| `iCloudBridge+Taken.swift` | A phone message is held on this Mac before it is answered: its turn runs beside the reads, a relaunch finds it again, no turn holds back another message, and it belongs to the pairing it was signed with, whose phone alone it is answered for |
| `iCloudBridge.swift` | The phone link as one published state: account, pairing, what the last read of the conversation said and what each send came to |
<!-- END GENERATED BLUEPRINT -->

#### PhoneSync/Zone

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/Zone/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/Zone/ -->
| File | Owns |
|---|---|
| `PhonePageBody.swift` | One page made ready for the phones: the Desk with its table drawn, or without the drawing when it can't be read or doesn't fit, and a page that can't go replaced by one that says why |
| `ZoneHand+Answers.swift` | A signed phone answer is saved with its request before either the waiting call or the asking conversation takes it. Both read the same checked photo. |
| `ZoneHand+Carrying.swift` | Everything else this Mac sends a phone goes as a letter in the zone; how a turn ended is written on the message it answers, words too long for it whole in a file under it, and an answer is accepted once its conversation is saved in the zone, and an alert is its letter and the record iOS shows it from |
| `ZoneHand+Files.swift` | The files under the Mac's messages: each named with its size and hash, owed in the store until the zone has it, the newest conversation's first, one that fails holds back no other, one larger than the zone takes goes as a smaller copy, named so, once that is made, and one no longer shown leaves its number empty and the zone |
| `ZoneHand+Growing.swift` | An answer as it is written: one record, named from its first word as the row it is saved as, that grows while a phone is looking, the words and the things shown among them with their files, each save after the last and no rest before the first word or words committed before work |
| `ZoneHand+Held.swift` | What this Mac holds of a phone's messages, settled with the zone: once per road every take that was only prepared is compared with the record there, and a message's end is written for the pairing it came from, before its held copy goes |
| `ZoneHand+Laying.swift` | The Mac's transcripts laid into the zone: every conversation, every row in its place, only what differs written, and what left the Mac taken out with its files; one laying comes from one reading, let go when it ends, and a conversation that changed meanwhile starts over before anything is taken out; an answer that ended rings the phone in the save that brings it; a row is drawn again only when its place, the drawing's form or anything it was drawn from differs, whatever build drew it, the newest first, and at utility priority while nobody waits for its conversation |
| `ZoneHand+Newest.swift` | The names of our conversation's newest rows, written as soon as those rows are laid, whatever other conversations do, and taken away when there is no conversation of ours; a phone that lacks many reads these first |
| `ZoneHand+Now.swift` | What waits, page delivery and saved reply readings for the phones. Only a change in what waits rings. |
| `ZoneHand+Pages.swift` | The agent's pages laid for the phones, each its own thing: written when its own reading moved and at no other time, only while a phone looks, when one asks for them once, or for the Doctor's repair, which writes them all; one that left the Mac is taken out, and none rings |
| `ZoneHand+Reading.swift` | What the phones wrote after this Mac's place: their messages, their letters and their own presence, which a message brings with it, the conversation someone speaks in there opened as a composer opens it (`HeldOpenings`), how long their last talks took, times only, the newest reading of each sense, and the pages it asks for though nobody looks; a page that could not be fetched is asked for again; the zone is read first and made only when it is missing, and an answer to a request stays, so there is only ever one |
| `ZoneHand+Requests.swift` | The Mac's requests of the phone, one Asked row per ID holding its pairing, return address, signed letter until pickup and first answer through delivery |
| `ZoneHand+Sources.swift` | What a phone row reads from outside its conversation, when a signal says it may differ: the conversations whose rows show a card, or name a Desk item by another title than it has now, are laid again, and so is the one being laid |
| `ZoneHand+Taking.swift` | A phone's message becomes the Mac's: its files and the words too long for its record fetched, itself held here, then the pen taken only if nobody changed it first, and only then answered; one that cannot be started ends in words and the line moves on |
| `ZoneHand.swift` | The Mac's hand on the conversation's zone: one road per pairing, replaced whole when its zone is gone, with a reader, and a layer of words, one of the names of the newest rows, one of files, one of what stands now and one of the pages, which lay nothing until there is a phone, woken by the bell, turns, saved rows and a page that moved, and resting exactly as long as iCloud asks |
<!-- END GENERATED BLUEPRINT -->

#### Settings

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Settings/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Settings/ -->
| File | Owns |
|---|---|
| `ChatSessionCommands.swift` | Resolve and execute mounted chat-session commands |
| `ComposerState.swift` | `ComposerState`: a conversation's message box as the window holds it, answered by every action that works it; `ComposerReading` says it or why it could not be read |
| `ConversationEntry.swift` | `ConversationEntry`: a conversation as chat.list finds it and every chat action takes and answers it; `ConversationList`, `ConversationExport`, `RepliesStopped`: the conversations whose reply a stop ended |
| `InboxNote.swift` | `InboxNote`: a note in the Inbox as it is listed and read; `InboxSettled` and `InboxActed`: what putting notes away and acting on one answer |
| `MobileTrustAction+PresetAction.swift` | trust preset action receipts |
| `MobileTrustAction+PresetPolicy.swift` | Plan the policy changes for a mobile Trust preset |
| `MoodTintPreference.swift` | Persisted mood tint preference |
| `NotificationDefaults+ToolInput.swift` | `NotificationDefaults`: `parseInput` |
| `QuietAdminActions.swift` | Register persona and introspection actions |
| `QuietArgumentRefusal.swift` | Typed argument refusal from an app-owned operation |
| `QuietChatSessionCommandPort.swift` | Mounted chat-session command interface |
| `QuietChatSessionScope.swift` | Conversation scope for a mounted chat command |
| `QuietChatTranscriptPort.swift` | Mounted chat transcript reads |
| `QuietCognitionLane+Settings.swift` | Cognition-lane fields for Settings |
| `QuietCognitionLane.swift` | Settings identity of a cognition lane |
| `QuietComposerCommandPort.swift` | Mounted chat composer command interface |
| `QuietComposerCommands.swift` | Inspect and act on a mounted chat composer |
| `QuietComposerEffort.swift` | Effort selection interface for a mounted composer |
| `QuietComposerModel.swift` | Model selection interface for a mounted composer |
| `QuietComposerOutcome.swift` | Composer command result, including the visible pane or the reading of an opened piece |
| `QuietInboxHost+Commands.swift` | Inbox command targeting, authority and receipts |
| `QuietInboxHost.swift` | Mounted Inbox interface for checked reads and actions |
| `QuietLowerOnlySettingsHost.swift` | Settings operations, lower-only rows and checked Slack policy |
| `QuietProviderAccount+Settings.swift` | Provider account fields for Settings |
| `QuietProviderAccount.swift` | Provider account facts used in Settings |
| `QuietProviderModel.swift` | Provider model facts used in Settings |
| `QuietSetting+Entry.swift` | `SettingEntry`: one setting as `setting.get` reads it and `setting.set` writes it |
| `QuietSetting.swift` | Checked setting declaration, read and write, with the page that draws its row where that is not its own (`shownOn`) |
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
| `TelegramContent.swift` | What a Telegram message carries beside its words, read once for a message, the one it answers and a forwarded one: the things to fetch, a place, contact card, poll or sticker in words, and what kind of thing cannot be read here |
| `TelegramLongPollSession.swift` | Per-session offset and health checkpoint state for Telegram long polling. |
| `TelegramMessage+Belonging.swift` | Which Telegram messages are one act of their sender: the pictures of one album, and what was forwarded together with the words sent along; what an edit changed, and what stands in the message after it |
| `TelegramOffsetCursor.swift` | `TelegramOffsetCursor`: monotonic; only missing state bootstraps |
| `TelegramPollBackoff.swift` | `TelegramExponentialBackoff`, `TelegramErrorLog`: bounded locked rotation |
| `TelegramPollLoop+Approvals.swift` | `TelegramPollLoop`: an allowlisted sender's card answers go to the card's matter's Inbox row |
| `TelegramPollLoop+Chat.swift` | Telegram chat turn execution, evidence and terminal outcome. |
| `TelegramPollLoop+ChatProgress.swift` | `TelegramPollLoop`, `makeTurnProgressCard`, `makeAssistantDelivery`, `makeProgressSink` |
| `TelegramPollLoop+Commands.swift` | Verified Telegram slash admission and checked command dispatch. |
| `TelegramPollLoop+Media.swift` | What kind of picture a fetched Telegram photo is, and the trace of a thing that could not be brought |
| `TelegramPollLoop+ModelCommands.swift` | Verified model menu commands, callback admission and model selection. |
| `TelegramPollLoop+Retry.swift` | Telegram retry continues proven-interrupted work, resends a kept answer or repeats finished work, bound to the conversation, message and requester |
| `TelegramPollLoop+Saying.swift` | What a Telegram message says, brought whole: `saying` reads it with what the agent itself sent before it, `things` fetches and hears, `prepare` puts the words, the attachments and what could not be read together for the turn |
| `TelegramPollLoop+SessionDelivery.swift` | Resolve bound destinations and join previews before journal recovery |
| `TelegramPollLoop+StateReceipts.swift` | `TelegramPollLoop`: sole checked state.json reader and mutation owner (`readState`, `mutateState`) for polling and status consumers; only missing state is empty, and unreadable/non-object state fails with a dedicated telegram/state.json error and is never overwritten; bot ingress validates its current identity without global-storage migration; `writeStatePatch`, `botTokenFingerprint`, `discoverSenders`; bounded setup pages persist in the canonical inbox before the bot cursor advances |
| `TelegramPollLoop+Status.swift` | Telegram command status and bounded turn previews. |
| `TelegramPollLoop+Transport.swift` | Checked Bot API calls; one send per admission; server-prescribed pacing and per-chat serialization |
| `TelegramPollLoop+TurnControls.swift` | `TelegramPollLoop`: `handleTurnControlCallback`, `refreshLiveTurnCard`, `requestLiveTurnStop` |
| `TelegramPollLoop+Updates.swift` | `TelegramPollLoop`: one claimed update's stages from durable claim to settlement: `processUpdate` (claim, offset, processing, completion), `routeUpdate` (card buttons, then the message), `readIncomingMessage` (sender, mention and attachment admission), `routeCommand`, `startChatTurn` (pinned session, Stop, and the tracked turn that holds its readings and its opening until it ends) |
| `TelegramPollLoop.swift` | Durable admission; admitted generation never replays from missing output; `tickOutcome` reconciles and processes durable claims before polling and processing new updates |
| `TelegramSaying.swift` | `TelegramSaying`: everything a Telegram user did in one act, read from one message and the parts that belong to it: what they said in their own words, the things it brings (those of the message it answers too), what it hands over from others with who wrote it, and what could not be read; what the sender forwarded is handed over, whoever wrote it first |
| `TelegramThings.swift` | `TelegramThings`: the pictures, sounds and files of one Telegram saying, each fetched and heard once, from the moment its message is claimed |
| `TelegramUpdate+Wire.swift` | Telegram message, update and poll decoding with exact numeric identity; an edit is read as its message, and a message holds the parts that belong to it |
| `TelegramUpdateClaim.swift` | Durable Telegram claim state, reply evidence and exact wire decoding. |
| `TelegramUpdateInbox+Belonging.swift` | What a new Telegram message has to do with those already claimed: a part or a correction goes into a claim whose turn has not begun, and names what it belongs to when it has; `begin` starts a turn only on the message as it stands; what the agent sent, found again by its message number |
| `TelegramUpdateInbox+Pruning.swift` | Bounded pruning of terminal claims with revision and index checks. |
| `TelegramUpdateInbox+Repair.swift` | Say which claim or index an inbox cannot read; preserve damaged claims and rebuild admission without replaying uncertain updates |
| `TelegramUpdateInbox.swift` | Checked Telegram update admission, mutation and indexed claim storage; a claim is found through its index by conversation, run and chat, and an unreadable one is set aside alone. An index that owed nothing owes nothing until it changes. |
<!-- END GENERATED BLUEPRINT -->

#### Turns/Admission

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Admission/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Admission/ -->
| File | Owns |
|---|---|
| `ChatTurnSteering.swift` | Open turns and waiting arrivals; joined-message evidence prevents guessed approval attribution |
| `GlobalHotkeyVoiceTurn.swift` | `GlobalHotkeyVoiceTurn`: each hold is one recording, begun at the press and bound to the conversation it began in, whose turn is prepared with the words as they come (`HeldOpenings`), then handed to normal chat admission or kept there unsent |
| `MessageAttribution+Admission.swift` | Bind verified senders and answering doors to incoming words |
| `MessageDelivery.swift` | Bind a saved message to the turn that took it, finish interrupted deliveries from the reader's checkpoint and resolve replays under the transcript lock |
| `NativeAgentEngine+IntentChat.swift` | `NativeAgentEngine.replyToIntent`; Capture location before queue admission; files come already read by the tray's rules |
| `OtherDoorTurns.swift` | Watch and settle other-session activity, one step per call the agent made: a call traced inside another (an `app` call's action, a batch's steps, a pane's first reads) folds into the call that ran it, which carries the worst outcome of what it ran and, as a batch, is named by the steps that ran |
| `TurnAdmission+AdmittedRun.swift` | Hold one Stop registration on the ingress Turn through producer settlement, a user's turn counted by `UserWaiting` for as long. |
| `TurnAdmission.swift` | Order per-session turns and release or hand off their waiting arrivals |
| `TurnArrival.swift` | Carry a door's words, attachments and row disposition, the turn that set going what came back (`setGoingBy`), whether the question needs its own answer, and whether it opens a turn with nothing said before (`fresh`), which no running turn can read |
| `TurnRequest.swift` | Build the held turn with explicit ingress facts |
| `UnsentSpeech.swift` | Spoken messages normal admission refused: kept on disk in their own conversation, under the identity they are sent with, with the reason and the user's corrections until sent or discarded; the saved words and a correction not saved yet are two fields, words equal to the saved ones are no correction, so a refused one stays with its reason wherever the window goes; each correction or discard is answered by the write that held it, and a discard that could not be written leaves the words where they are |
| `UserTurnStamp.swift` | The last verified user turn across doors, with the preceding instant held by the arriving turn |
| `VoiceInputCapture.swift` | One Mac recording: consent, the microphone open before anything else with its sound kept (`VoiceSound`) until the recognizer is ready, the floor until a newer press takes it, live capture across audio devices with how loud it is, then final words with their clip or the real reason |
<!-- END GENERATED BLUEPRINT -->

#### Turns/Outcomes

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Outcomes/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Outcomes/ -->
| File | Owns |
|---|---|
| `OutcomeDimensionStateAudit.swift` | Audit outcome evidence and dimension distributions |
| `OutcomeDimensionStatePopulationReader.swift` | Read a bounded population of the outcomes saved with replies |
| `OutcomeTraceIdentity.swift` | `OutcomeTraceIdentity` enum; `normalized` |
| `ResponseOutcomeObservationV2+Turn.swift` | `ResponseOutcomeObservationV2`: `make` |
| `ResponseOutcomeObservationV2.swift` | Versioned outcome evidence and tool and motor references, saved with the reply |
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
| `MacChatTurnExecution.swift` | `NativeAgentEngine`, `TurnsFacade.runtime`, `MacChatTurnPresentationPort`; Ordered stream settlement; a conversation cleared with its panes and their drawings, and let go through one door (`letGo`: its panes, drawings, messages and standing transcript), when the user archives it or when retention says it is past its time and nothing of it is in use (a live or waiting view, a running turn, the selected conversation) |
| `MacChatTurnLifecycleReducer.swift` | Reduce checked lifecycle facts into native presentation state |
| `MacChatTurnLifecycleRestartRepair.swift` | Reconcile persisted lifecycle state with exact transcript proof |
| `MacChatTurnLifecycleState.swift` | Hold payload-free lifecycle state and accepted evidence |
| `MacChatTurnLifecycleStore.swift` | `MacChatTurnLifecycleStore`; Exact-turn durable lifecycle |
| `MacChatTurnPresentationPort+Admission.swift` | Accept native chat turns, save a control handoff's message before it stops anything, so one sent again stops nothing, release Send at registration and hold a card until its turn takes it, save a continuation only onto the tail it was checked against, and publish start evidence |
| `MacChatTurnPresentationPort+LifecycleIntake.swift` | Accept and apply native presentation evidence |
| `MacChatTurnPresentationPort+Retry.swift` | Retry a native chat turn with its retained evidence; its Stop is registered before its lifecycle is published |
| `MacChatTurnPresentationPort.swift` | `MacChatTurnPresentationPort` protocol; `captureMacWorkContinuation` |
| `MacChatTurnRuntime+Commands.swift` | Bind native chat turn commands to the runtime |
| `MacChatTurnRuntime.swift` | Canonical Mac admission, lifecycle and preview state |
| `MacChatTurnStreamSettlement.swift` | Joined Mac/helper stream settlement |
| `MacChatTurnTranscriptProofReader.swift` | Read bounded exact terminal proof from a transcript; a turn with no reply that left the no-account card open waits on the person |
| `ReadAloud.swift` | What this Mac reads aloud, each reading held by its operation from the first moment and shown to the window: an answer as it grows, once, in the conversation the user has open and only when they asked for it, taken up again when their words join its turn, or one message they chose; and where they cut in on it, kept for their next words there; one heard to its end is known (`ForPerson`) |
| `StepThing.swift` | `StepThing`: the one thing a finished step read or opened, as the link that opens it for the user: a file at the path its owner resolved in the answer, a Desk item, a memory, a message, a web page, an agent's thread or a page of the app; a step has it only when every operation in it names that same thing |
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
| `ChatGeneratedImageArtifacts.swift` | `ChatGeneratedImageArtifacts`; the pictures and files a reply carries, in the order shown and each at its place, each picture backed by its receipt and each file by the copy taken when it was allowed |
| `ChatLiveTap.swift` | Its root's turns as they happen, each event naming the row its reply is saved as, given to whoever shows them on the phone |
| `ChatOrchestrationClient+Factories.swift` | `makeChatOrchestrationClient`; `makeGatedToolDispatchClient`; Shared canonical gated construction |
| `ChatOrchestrationClient+Types.swift` | Chat response, orchestration errors, sink aliases and enqueue receipt |
| `ChatStreamAccumulator.swift` | Coalesce stream deltas and publish final output, publishing retained prose before action and every word before a shown thing |
| `ChatStreamErrorText.swift` | `ChatStreamErrorText` enum; `normalize` |
| `ChatTurnFailure.swift` | `ChatTurnFailure`; Retry from exact dispatch/effect evidence |
| `ChatWrittenFileArtifacts.swift` | `ChatWrittenFileArtifacts`: whole-file receipt selection and canonical recovery references |
| `CodexCompletionTranscriptEvidence.swift` | Read exact completion, attachment and saved-input evidence |
| `MacChatFiles.swift` | The Mac composer's read-only snapshots, screen originals with pointer fractions, sources and live folder grants by id, released with the last draft or message |
| `NativeAgentEngine+SessionDelivery.swift` | Bound-route reply delivery through canonical transcript and transport journals |
| `ProactiveAssistantSpeech.swift` | `speakProactively`; Locked deduplicated speech and destination reconciliation |
| `ProducedChatTurn.swift` | Result and delivery evidence held for settlement, one reference to everything that settles it |
| `SessionTurnDelivery.swift` | Session-owned live delivery; a run with nobody to deliver to live says so in its trace, and its answer is in the transcript |
| `StructuredChatExecution.swift` | Pair a chat response with its typed execution outcome |
| `Turn+Causes.swift` | The experiences a turn answers to: the happenings that woke it or the message it hears an answer to. What it hears is born with them |
| `Turn+Lessons.swift` | The lessons about its acts that reached the agent in this turn; each act made after them says they stood beside it |
| `TurnRunner+Asked.swift` | `TurnRunner`; A conversation holds one card for one question: the newest asking takes the place of every earlier one still open, each naming the card that took its place, or gives its continuation to the one being answered now; the card and what gives way to it are one write, and a repeated filing of the same card keeps it |
| `TurnRunner+AttachmentPersistence.swift` | Persist attachment bytes under their own kind of file |
| `TurnRunner+Attachments.swift` | Trust-gated images (recognized words without vision) and bounded document excerpts; audio stays attached, and a file of any other kind is handed over unopened; what a file is called, holds and is kept at reaches the model as one escaped line of data |
| `TurnRunner+CognitiveProjection.swift` | Prepare, deliver and commit the turn's cognitive projection |
| `TurnRunner+Continuation.swift` | Recover saved replies and reconstruct checked continuation input |
| `TurnRunner+EphemeralToolTurn.swift` | Part and ephemeral turns stamp heard and answer births through success and failure |
| `TurnRunner+HumanConversationReply.swift` | `TurnRunner`; `appendHumanConversationReply` |
| `TurnRunner+InteractionTranscript.swift` | `TurnRunner`; Card rows and redacted receipts, and the views the call showed, named on its row |
| `TurnRunner+LivedObservations.swift` | `TurnRunner`; Explicit provenance and bounded cognitive events |
| `TurnRunner+OfferedTools.swift` | Filter offered tool schemas in canonical order |
| `TurnRunner+RuntimeHelpers.swift` | Hash recalled-memory identities for response context comparison |
| `TurnRunner+SessionIndex.swift` | Publish session titles, counts and transcript generations |
| `TurnRunner+SessionMeasurement.swift` | `TurnRunner.withSessionContextMeasurement`: Bind request tail fitting to its turn |
| `TurnRunner+SpeakerEvidence.swift` | Read verified speakers, joined asks and exact quoted requests |
| `TurnRunner+Spot.swift` | The area the user holds on a picture or a movie as the model sees it: the outlined whole and its detail from the same frame; not looked at when Image understanding is off, and said so, as it is when the file can't be drawn |
| `TurnRunner+Standing.swift` | The account and model a turn thinks with: what is chosen now, the wait while none of it stands, and the turn carried on from its own checkpoint when the choice changed under it |
| `TurnRunner+StandingBotModel.swift` | Helper rounds, budget and stop boundaries, validated reports and action-free correction |
| `TurnRunner+StreamFacade.swift` | `TurnRunner`,`chatStreamExecution`,`ChatStreamExecution` |
| `TurnRunner+StructuredChat.swift` | Execute and settle structured chat with current helper notebook access |
| `TurnRunner+ToolDispatching.swift` | `TurnRunner`: `makeTracedGatedDispatcher` |
| `TurnRunner+ToolReceipts.swift` | `ToolReceipt`, `ToolProgress`; `TurnRunner.persistToolReceipt` |
| `TurnRunner+TranscriptAppend.swift` | Compose transcript rows, measure what a row shows, whoever sent it, stamp provenance and what an answer stood on, commit under lock and publish, a piece in Make the user held as they wrote keeping where they said it; a replay returns the reader of the original message |
| `TurnRunner+TranscriptFailures.swift` | Record visible transcript failures and find completed runs |
| `TurnRunner+TranscriptIngress.swift` | Save arrivals, clear queue markers, reconcile ambiguous writes and identify hidden inputs without a user row at the checked revision |
| `TurnRunner+TurnExecution.swift` | Execute turns through admitted routes with resolved budget and provenance |
| `TurnRunner+TurnSettlement.swift` | Save the transcript before settling an answer with its question, verify silence and preserve terminal evidence |
| `TurnRunner.swift` | Construct the chat client, bind admitted provider and model, and enter chat |
| `TurnSettle.swift` | `TurnSettle` enum; `recordDispatch`, `requestedResultIntent`, `takeStreamSuffix`, `transcriptRow` |
<!-- END GENERATED BLUEPRINT -->

#### Waiting

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Waiting/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Waiting/ -->
| `NativeAgentEngine+Waiting.swift` | Give each waiting list published to the Mac face, Today and the Inbox |
| `WaitingFace+Reading.swift` | What waits on the user as facts a page reads (`waiting`), and as the agent reads it: a turn shown a matter another agent's words are in is marked with whose they are, and a passing glance names such a matter without its words |
| `WaitingList+Matters.swift` | Which held records wait on the user, each once and whole: a pending approval owns the Inbox ask, job card and Desk wait that mirror it, a Desk item owns its question, every asking for the same grant is one matter its newest leads, an ask whose approval is gone says so and can be let go, each phone waiting to pair is its own, another agent's session that waits on the user is one with its question and where to answer it, and one still waits until it is answered, let go or withdrawn; whose words each carries, and the conversation its card stands in |
| `WaitingList.swift` | `WaitingList`, the one owner of what waits on the user: approvals, Inbox asks, Desk items, jobs, iPhone pairing and other agents' sessions held apart, a change reading its own source again, one publication, and the sources it could not read named beside what it holds; it has the owners put right a card its approval has no card for or has already settled, and a Desk question its approval answered |
<!-- END GENERATED BLUEPRINT -->

## Shared Source Map

### Package

Directory: `Modules/NativeAgentShared/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentShared/ -->
| File | Owns |
|---|---|
| `Package.swift` | Shared package manifest: Mac/iPhone library target, platform floors and shared source dependencies |
<!-- END GENERATED BLUEPRINT -->

### NativeAgentShared

Directory: `Modules/NativeAgentShared/Sources/NativeAgentShared/`

`LatestRead` owns which read of a snapshot may publish. A read returns its own result and
publishes unless a later-started one already has or its reader was cancelled; a publisher
that declines leaves earlier reads eligible; a committed `write` ends their rights.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentShared/Sources/NativeAgentShared/Chat/ Modules/NativeAgentShared/Sources/NativeAgentShared/DeviceSync/ Modules/NativeAgentShared/Sources/NativeAgentShared/Experience/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceLink/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceLink/Acts/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceLink/Faces/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceViews/ Modules/NativeAgentShared/Sources/NativeAgentShared/Faces/ Modules/NativeAgentShared/Sources/NativeAgentShared/MobileSnapshots/ Modules/NativeAgentShared/Sources/NativeAgentShared/PartFace/ Modules/NativeAgentShared/Sources/NativeAgentShared/Primitives/ Modules/NativeAgentShared/Sources/NativeAgentShared/Sight/ Modules/NativeAgentShared/Sources/NativeAgentShared/Speech/ Modules/NativeAgentShared/Sources/NativeAgentShared/Transcript/ -->
| File | Owns |
|---|---|
| `ChatAttachmentTypeResolver.swift` | Chat file types, the kept kind of any other file, picture types by pasteboard identifier and byte limits |
| `ChatComposerModelGroup.swift` | Account model choices, vendor sections, picture support and listed rates |
| `ChatMessageMetadata.swift` | Persisted attachment, attribution and turn metadata, what the user held as they sent the row, where the voice stopped and where a phone message joined the answer, and the views a row shows |
| `ChatMessageOriginMetadata.swift` | Message provenance and recorded user identity |
| `ChatMessageRecord.swift` | Persisted transcript row, metadata, card references and, for the phone, the last drawings of the views shown on it |
| `ChatSession.swift` | Saved chat session identity and thread metadata |
| `ChatSessionNavigation.swift` | Session selection, sidebar order and reading anchors |
| `ChatSlashCommands.swift` | `ChatSlashCommandRegistry`, `ChatSlashCommandRouting`: one immutable command vocabulary and recognition |
| `ChatThreadKind.swift` | Chat thread classification and surface routing |
| `ConversationAnchorPin.swift` | Saved transcript anchor session ID, source and update timestamp |
| `DraftRevision.swift` | The answer and version opened in Revise, with the visible draft as it stood before the edit. The user row itself holds the edit |
| `HeardTo.swift` | `HeardTo`: where an answer spoken aloud was cut short, by the answer it was and the last phrase heard whole, and whether the user cut in or the voice was stopped: kept on the next message they send in that conversation, told to the agent in one line there and drawn in the answer where it happened. A sender that knows none sends none |
| `InHand+Handed.swift` | `InHand.Part`: one thing a message hands over that its sender did not write there and then, with what it is and whose words it is; `InHand.handed` makes one thing in hand of all of them, every line of theirs marked so none can pass for a heading |
| `InHand.swift` | `InHand`: the one thing the user holds in a conversation, words selected there or one thing by its name (a Desk item with the question it asks among them, `asked` naming that very question by the waiting row it is and its words), by the message, block and place it stands at and never by a character range, or, for a piece in Make, by its ref and version; or a thing from outside every conversation (`outside`), words selected in another app, what stood under the pointer, what a message hands over from others or a notification, which carries the conversation and message it names until the body looks them up; a chart reading frozen at the press (`Point`), an area of a picture or of one moment of a movie as parts of the whole (`Spot`), with the revision of the copy on screen and the file the body found it in; how it goes with a message from the phone; its words whole up to what a window carries, so the body can take secrets out before anything is shortened; the line it is shown as, cut at a word; what stands in its place when its words are gone; and, on the message it was sent with, the sentence the body told the agent once, unreadable to everyone when what the user would see beside it is missing |
| `MadeFile.swift` | One version of a thing the agent made, asked for by the phone and carried from the Mac part by part: which piece, which part, what the file is called and how many parts it has |
| `MessageAttribution.swift` | Recorded author, delivery evidence and reported sender thread for one message |
| `MultimodalAttachment.swift` | Live attachment identity, media, speech, place in the reply and the shape it was measured to have as it was shown |
| `NAChatDirection.swift` | Signed message delivery directions |
| `PersistedAttachment.swift` | A saved attachment, the one coder of its row, there and back: its reference and preview, and where a thing the agent showed stands in the reply, its shape and its chosen Make version |
| `PictureTaken.swift` | `PictureTaken`: when and where a picture was taken, read from its own bytes in the one shape a camera writes, laid back into a redrawn picture and said in one line |
| `ReceiptAct.swift` | `ReceiptAct`: one numbered operation of a batch or script, as its saved row's evidence keeps it when the whole receipt was too long to keep: the action, how it ended, whether it changed anything, the ids it returned and the receipt its undo goes by |
| `SessionContextStatus.swift` | Observed provider input, turn deltas and share of the selected model's window |
| `ShownView.swift` | A view shown in a conversation: `ShownView`, what the row of the show names (the pane, that one showing and its title), `ViewHost`, where a view out of its conversation stands (the desktop, the Work pane, or the HUD's card, where it rests as its line), and `ViewDrawing`, that showing's still as the conversation keeps it (its face at rest, its glass, when it was drawn and when it ended, no end while it is live, and why it could not come back when it is kept closed, never on disk), at most `byteLimit` on disk, and `ViewAsk`, what the place asks of it: to be seen, opened again after a failed return, or let go; or what the user did with its line: `read` or `sentBack` with the exact line seen and, when put back, the tone it came out for |
| `UndoEnding.swift` | `UndoEnding`: how taking one change back ended, kept on the change's own saved row by its receipt: the undo that did it, whose it was, when, and whether it took or could not be confirmed |
| `UndoStep.swift` | One saved change by receipt, the owner's two observations and the name of a removed piece |
| `UserMessageIntentSignals.swift` | `UserMessageIntentSignals`: lexical signals grant no effect authority; the window and the body read one control-phrase match |
| `ViewLine.swift` | The line a view rests as: the result and its tone, whether that tone is news, and a failed or stale reading kept distinct from calm |
| `WordlessMessage.swift` | The words older messages were saved with when only a file was sent, read back as no words |
| `BridgeError.swift` | iCloud container and pairing failures |
| `BridgeMessage.swift` | Signed device envelope, exact reply correlation and inner HMAC; what the user typed (`text`) and what they shared from another app (`handed`) are two signed fields, and a share says it is one (`isShare`) in the signed metadata |
| `CloudKitDeviceTransport+Alerts.swift` | What wakes a device: the subscriptions iCloud holds for it, each with its dated outcome, and the record a phone's alert is shown from, which says only what iOS shows and whose letter it belongs to |
| `CloudKitDeviceTransport+PairingStatus.swift` | Account-slot claims, pairing, presence and serialized status delivery |
| `CloudKitDeviceTransport+Retention.swift` | Bounded oldest-page record retention; subsequent sweeps advance through confirmed deletions; each page gives way while a user is waiting |
| `CloudKitDeviceTransport+Subscriptions.swift` | Visible alerts and pairing, exact registration proof, and what the old road kept in the account, the mailbox's and the pages' subscriptions and each side's own status copy, taken out once |
| `CloudKitDeviceTransport.swift` | One device's hand on its iCloud account: which pushes are its own, the account's failures, single saves and what an error means, with the wait iCloud asked for |
| `DeviceApprovalSignature.swift` | `DeviceApprovalSignature`: device identity and approval verification; outer HMAC required |
| `DeviceCloudKitPreflight.swift` | `DeviceCloudKitPreflight`: entitlement/container admission before constructing CKContainer |
| `DeviceEventIdentity.swift` | Stable cross-device notification/collapse identity and shared authenticated notification category construction, with what a locked screen says in place of the words |
| `DevicePushRegistration.swift` | The two things iCloud can wake a device for, and the dated outcome of asking for each |
| `DeviceSyncAccountFailure.swift` | CloudKit account refusal and retry eligibility |
| `DeviceSyncDrainResult.swift` | Checked device-sync receive outcome |
| `DeviceSyncError.swift` | Device-sync error vocabulary, user-facing detail and how long iCloud asked to be left alone |
| `DeviceSyncRecovery.swift` | Recovery cancellation and applied-data observation |
| `DeviceSyncSendOutcomeUnknown.swift` | Signed send with unresolved delivery and what broke the save |
| `DeviceSyncTransportConstructionFailure.swift` | Transport configuration and entitlement failures |
| `DeviceSyncTransportResolver+CloudKit.swift` | Entitlement and container checks for CloudKit transport construction |
| `DeviceSyncTransportResolver.swift` | Checked device-sync transport configuration |
| `ICloudBridgeConstants.swift` | Bundle-owned iCloud identity and shared wire/storage namespaces |
| `ICloudChatFileAccessPolicy.swift` | `ICloudChatFileAccessPolicy.Mode`, `normalized`: invalid modes stay refused; a saved ceiling is read in one place (`Ceiling(saved:)`), and written back as it was read; the `asked` mark older records carry holds nothing |
| `ICloudTransactionRecord.swift` | Durable request and response identity and state |
| `KnownWord.swift` | `KnownWord`: one alert or finished piece the user now knows, as a phone and its Mac tell each other in a letter; a letter that names neither says nothing |
| `NADeviceRole.swift` | Mac and phone sync roles |
| `NADeviceSyncRecordType.swift` | CloudKit device-sync record families |
| `NAMacPresence.swift` | Mac presence renewal, phone contact window and the word the Mac leaves with |
| `NAPhoneForegroundPresence.swift` | Signed phone activity and verification window |
| `PhoneAlert.swift` | The only words outside a phone alert, from the agent's name, kind, count and due time, even for an old letter or one the phone cannot read |
| `PhoneConnection.swift` | `NAPhoneConnection`: pairing steps shared by the phone and Mac, transport and exchange assessment; `NAPhoneStanding`: connected and can-approve |
| `PhoneMacControlAction.swift` | Phone Mac-control routes with native executors; Trust admission stays separate |
| `PhonePlaceEvent.swift` | `PhonePlaceEvent`: authenticated cross-device place observations |
| `PhoneRequest.swift` | `PhoneRequest` and `PhoneRequestResult`: typed signed bodies over the device chat lane; an ask for a photo or a place waits until it is answered or taken back, a settings change names the open session and the value it replaces |
| `PhoneSenseEvent.swift` | Authenticated phone observations and setup evidence; confidence never proves absence |
| `PhoneSenseSetupCheck.swift` | One small fact on a phone message that goes anyway: when the phone last read its sense setup and found what it already told the Mac |
| `Experience.swift` | Canonical experiences with birth steering stamps, when and by what evidence the user came to know one, and obligation lifecycle contracts |
| `Happening.swift` | `Happening` and `Thought`: the one form of every change the agent's attention takes in, with a short preview, the content it is heard by, the letters it brought and the admitted queue text |
| `RunDocument.swift` | One saved run's complete read-only document, shared by every door |
| `RunKindVocabulary.swift` | Safe display names for extensible run kinds |
| `RunRecord.swift` | RunRecord: shared Codable run-history fields |
| `ArtifactGrant.swift` | Granted artifact bytes, resource reference or local attachment receipt |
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
| `ContactSendRequest.swift` | Contact target, outgoing message and the identity its line keeps |
| `ConversationAsk.swift` | The one question a window asks about a conversation: the stretches of it the window holds, each by its first and last row and how much more is wanted at either end, the place it reaches for, and what it holds by last answer or by digest. An answer gives the order or edits to it, the changed rows and the gaps |
| `ConversationExportRequest.swift` | Conversation identity and export destination |
| `DeskCommandRequest.swift` | Desk command and work item identity |
| `DocumentRequest.swift` | Session or document subject and requested presentation |
| `FaceContactThreadCommand.swift` | Contact thread action and target |
| `FaceDemand.swift` | Typed on-demand renderer reading, the feed key that belongs to one view's own search, which readings are a look that ends while its pane is folded, and `line`, a view seen as the line it rests as, which is no look and holds its reads |
| `FaceEffectDisposition.swift` | Completion or skip of a renderer effect |
| `FaceEffectReceipt.swift` | Scoped renderer-effect settlement |
| `FaceEffects.swift` | Evidence of effects from an attempted action |
| `FaceNavigationDisposition.swift` | Navigation mount, queue or unavailability |
| `FaceNavigationRequest.swift` | Destination and presentation policy |
| `FaceSendOptions.swift` | Chat send bubble presentation and option validation |
| `GrokCredentialWrite.swift` | Submitted Grok credential fields |
| `HandOver.swift` | `HandOver`: what the user hands over from outside the app in one arrival, a thing for the hand, its optional screen bounds from the main display’s top left, files and pictures for the tray and a question for an empty field, nothing at all when the user only asks for the chat; `BannerReply`: the words the user typed into a notification, with the conversation and message it names or the notice itself and, when the conversation refused them, why |
| `MacControlRequest.swift` | Named Mac control and supplied arguments |
| `MakeExportChoice.swift` | Make export destination choice and label |
| `MakeExportDestination.swift` | Where a Make piece is saved: the conversation's project folder, a place the user picked, or only the question which folder the project has |
| `MakeExportRequest.swift` | Make reference, version and export destination |
| `NavigationReceipt.swift` | Navigation disposition and failure |
| `NotificationResponse.swift` | Notification response identity and selected action |
| `OAuthPresentationRequest.swift` | Authorization URL and presentation identity |
| `PageActRequest.swift` | Page control, submitted values, operation identity and what the user held in hand as they pressed |
| `PageRenderRequest.swift` | Page raster request, dimensions and barrier |
| `PageRenderResult.swift` | Raster and barrier acknowledgment |
| `PaneDrawRequest.swift` | The agent's ask to see its own pane or kept page: the face and levers to draw, which pane of the conversation it is and the host it is out to (none in its conversation), the surface whose look it takes (its conversation, the HUD or the Work pane), its width (`PaneRoom.widths`), how far down the whole of it to begin (`from`, none for a first look), the pane's own glass look and the turn that asks, so the window can say the user closed the Work pane in it |
| `PresentationChoice.swift` | Optional window and Screen alternatives, their durable owners and the Face's pending answers |
| `ProviderConnectionWrite.swift` | Provider connection credential request |
| `ProviderTestReply.swift` | Provider connection test outcome |
| `ProviderTestRequest.swift` | Provider test connection and model selection |
| `ResourceGrant.swift` | Named resource grant, access mode and checked bookmark resolution |
| `SendRequest.swift` | Session-bound draft send, its options, the message id the face drew it under, when the user submitted it, what they held in that conversation then and what the agent's card showed beside their words |
| `TrustPresetRequest.swift` | Requested Trust preset and confirmation |
| `UpdateInteraction.swift` | Requested update interaction |
| `UpdatePresentationEvent.swift` | Update prompt, progress and result payload |
| `UpdatePresentationRequest.swift` | Update operation and presentation event |
| `VisibleReplyReceipt.swift` | Each reader’s visible conversation, replies eligible for sight and input, the painted set when separate, and a reply the reader entered directly |
| `FaceClient.swift` | `FaceClient`, `FaceActHandler`: the one way a window view acts on the agent over the pipe |
| `FaceEnvelope.swift` | Complete typed act/call vocabulary and correlated replies on the body–face pipe, each act, call and reply handed on as one reference |
| `FaceLink+Pipe.swift` | Ordered binary framing and parent/child pipe I/O; a write the other side is no longer there for ends writing only, and what it said last is read to its end |
| `FaceLink.swift` | Typed destinations for a chat, a message in a chat, pages, cards, dreams, web links, a letter in Mail or a conversation in Messages, and the Mac's Internet Accounts |
| `FaceLinkLog.swift` | Body and face link record of the recent past, turned over at 32 MiB; identities, and names and failures redacted where they enter, no payloads; lines built off main, the ones waiting written together, and the window's last main-thread work note |
| `FaceValueRegistry.swift` | Stable wire names for every Shared face value; unknown or ambiguous names fail decoding |
| `AgentScreenFace.swift` | Selected Agent room, scope, reading text and read state |
| `CardIdentity.swift` | Card identity and exact revision |
| `CognitionFace.swift` | Resident cognition controls and readback |
| `ComposerControlsSnapshot.swift` | Composer control state used for a send |
| `ComposerSnapshot.swift` | Draft text, revision, edit time and attachments |
| `ContactMessageStanding.swift` | The words a sent message's standing is shown in, and what pressing them says |
| `ContactThreadFace.swift` | Contact thread lines, pending flight and commands |
| `ContactsFace.swift` | Contact inventory and reading state |
| `ContextFlowHealthFace.swift` | Context-flow health and its detail |
| `ContextReceiptFace.swift` | Context budget, included layers and read status |
| `ConversationFace.swift` | What a conversation is now: its revision, the row being written whole, the newest thing the agent said in it, whether it waits on the user, and its reading state |
| `DeskDiagnosticsFace.swift` | Desk diagnostic rows and reading state |
| `DocumentSubject.swift` | Typed identity of a requested document, and the one a page row opens: a helper run opens that run |
| `DriverIdentity.swift` | Identity for pointer or keyboard control |
| `FaceAttachment.swift` | Attachment identity, local preview, bytes or granted resource, and the transcript type its kind is saved as |
| `FaceContact.swift` | Contact identity, portrait and availability |
| `FaceContactFlight.swift` | Pending contact message and delivery state |
| `FaceContextFlowHealth.swift` | Context-flow health states |
| `FaceDestination.swift` | Destination identity, target item and notification page routes |
| `FaceGraphEdge.swift` | Graph edge endpoints, label and weight |
| `FaceGraphEntity.swift` | Graph entity identity, detail, weight and last observation |
| `FaceMakeVersion.swift` | Make version identity, the title a person would call it by, what was asked for, and what it is before it is opened: its file type, its own size and a video's length; the file name it goes out under; whether it can be made again, and the pictures and settings it was made with; what was said to have changed; what the user said of it, by the message and the spot, and the names of the files it was made by; whether it is changed by hand where it is drawn, whether it is a live view, and whether it is a film of places |
| `FacePaletteTarget.swift` | Typed destination for a palette search result |
| `FacePresentationPolicy.swift` | Foreground, quiet or the morning offer of Today |
| `FaceReadState.swift` | Waiting, ready and unavailable feed states |
| `FaceRect.swift` | Codable rectangle for renderer geometry |
| `FaceRefreshScope.swift` | Scope for a renderer feed refresh |
| `FaceResolvedAttachment.swift` | Display source, media kind, for a picture its upright size in pixels, for anything drawn as itself its shape and for a shown view its drawing |
| `FaceThreadLine.swift` | Contact thread line identity, speaker, text, date, the standing of a sent message and the saved entry of a helper reply |
| `FaceVoicePhase.swift` | Voice operation phases |
| `GlassLook.swift` | `GlassLook`: the look of the HUD's glass the agent tunes, a tint (`#RRGGBB` or a tone token) and a clearness (how much desktop shows through, 0 solid to 0.7 clear), HUD-wide as the standing preference (`nativeagent.hudGlass`, none meaning today's black at 0.33) or one pane's own over it, field by field; the words' own dark edge (`edge`: today's halo up to today's clearness, deepening and widening with it past that); and the ground drawn from it (`Drawn`), kept legible by construction: over a white desktop under the whole stack words can sit on (the pane's ground and brightest sheen, a nested surface's ground and sheen, the hover wash), the ink judged against its own edge over it, the clearness capped and then the tint darkened, its hue kept, until the white words and the secondary words both read at 4.5:1, the floor for text up to 17 points, with the bare stack's contrasts, the edged ones and the solid ground's under Reduce Transparency measured and said, as the window drew it or as saved |
| `HelperRunsFace.swift` | Helper run results and reading state |
| `HelpersFace.swift` | Helper inventory and reading state |
| `KnowledgeGraphFace.swift` | Graph entities, relations and reading state |
| `LayoutFace.swift` | Checked shell layout and active profile |
| `LeavingFormat.swift` | The files others open that a made piece can be written as, and which of them each kind of piece can be |
| `MacControlFace.swift` | Mac control allowance, handoff evidence and read state |
| `MadeSight.swift` | A made piece asked for in the window (`MadeAsk`: one version, or none to follow the newest), and what the open piece says stands there (`MadeSight`: the version picked, if any, the one shown, the newest, and whether it is drawing, shown, failed, gone or no piece, with whose pick it is) |
| `MadeVersion.swift` | The piece and version chosen for a reply, independent of whether its dimensions could be read |
| `MakePreviewFace.swift` | The Make version on screen: its kind and type from its bytes, its granted files, its reading state and, for a live view, the page it stands on |
| `MakeShelfFace.swift` | Make versions, the tries kept beside them that were never shown, and inventory reading state, and the pieces themselves, each by its newest version, newest first |
| `MarkPresentation.swift` | One ring the agent points with: screen rect, label, the app it marks and the agent's name, or one of the app's own controls by name for the window process to find |
| `MemoryDiagnosticsFace.swift` | Memory diagnostic values and reading state |
| `MicrophoneFace.swift` | Whether a recording holds the Mac microphone, so the window's own sounds stop and stay stopped |
| `MoodFace.swift` | Current mood warmth and read state |
| `NamedThingFace.swift` | The one thing the user's words name, as it stands: the name as they wrote it, the card's line, where it opens, whether it waits on the user, and a made piece's newest version for its picture |
| `OnboardingFace.swift` | Onboarding guidance and available steps |
| `OwnControlName.swift` | `OwnControlName`: the spoken names of the app's own controls the agent may ring by name, matched without case |
| `PaletteFace.swift` | Everything an open palette can jump to, held whole while it is open, and the passages one query finds inside conversations and memories |
| `PaneDrawing.swift` | The window's drawing of the agent's pane: its PNG at 2x, the surface and width it was drawn at and where that width came from, where the pane shows now and, for a live pane, the window's presentation of it, and which points of its whole height this drawing holds (`from`, `to`, `whole`) |
| `PaneRoom.swift` | The agent's pane windows as the window process places them: what the agent asks of one (open it, close it or all of a conversation's, a named place, a point, a size, the presentation revision a show published, whether it comes back quietly, the host it is out to, which alone gives it a window, and the pages a close puts back in their conversations, whose windows keep their frames) with the accepted values, and the room it answers with: each display's visible frame, the HUD's own panes, the agent's panes (each with its own glass look, when it has one, and what keeps it from drawing, when something does) and the frontmost app's windows (app name and frame; nil when unreadable), in points from the main display's top-left, y down, with the HUD's glass as the window resolved it, whether Reduce Transparency draws it solid, why a show's height is not settled when it is not, which part of a place and size asked was held and why when one was, the last place and size it accepted for the pane (`accepted`), and where the window presents each pane asked about (the shown pane, or every pane a room read names, each with the host it is out to, `Standing`; `Presentation`, from the presentation the window has mounted: visible, drawing, in its conversation out of sight, in a conversation not open, held, held for another conversation, waiting for Advanced, closed by the user, closed, folded to an orb, covered or unable to draw, in the window's words) |
| `PaneViewSight.swift` | What a pane's live page shows as the window process holds it, for the agent's pane.read: its view's key, the admitted address it was given, the address it is on now, its title, its visible text (bounded) and why it could not be read |
| `PartFace+CardRow.swift` | Card row projection from a published page |
| `PointerPresentation.swift` | Pointer position and current presentation |
| `ProtectedWindow.swift` | Native window identity and bounds |
| `ProtectedWindowsReport.swift` | Renderer-protected window inventory |
| `RendererInspectorReport.swift` | Renderer Inspector subscription and observation state |
| `RunFace.swift` | Checked run record and read state |
| `SaidWords.swift` | `SaidWords`: the newest thing the agent said to the user in a conversation, known by its turn (its message when it has none), which settlement does not change; the message that draws it, whether it is still being written, its length, and whether it asks something or the conversation waits on the user |
| `SceneReport.swift` | Renderer scene identity, destination, sessions and mount state |
| `SecureCardFace.swift` | Protected card entry fields and controls projected by the interaction owner without secret values |
| `SenseViewFace.swift` | Selected sense reading, resource grants and read state |
| `TranscriptFindAnswer.swift` | `TranscriptFindAsk`, `TranscriptFindAnswer`: words to find in one conversation and where they were said, newest first and grouped by the block that holds them, with running counts and an index by block, so a place's number and back is a lookup; the finished part travels once (`id`, left out for an asker that has it, `completed`) and the reply being written beside it each time |
| `TranscriptReaderGeometry.swift` | Reader viewport dimensions and content position |
| `UnsentSpeechFace.swift` | Words said into a conversation that could not be sent, each with its real reason; `text` is what is saved and `correction` what the user has written over it that is not saved, with why |
| `VoiceFace.swift` | Voice operation, transcript with live speech segments, phase and how loud the voice is, in quarters |
| `WorkDetailFace.swift` | Work item detail and source reading |
| `WorkPaneSnapshot.swift` | Work pane page and presentation state, with what an opened made piece says stands there |
| `WindowProcess.swift` | `WindowProcess`: a window's process as the system tells of it: the windows that already stand, this user's own running this app's window executable under the path a body started it by (a bundle renamed or removed since keeps it; one opened by hand lacks the body's mark and is none) with no body left or with the body asked about; asking one to land its files and go, and its end |
| `WireFailure.swift` | Structured face failure and localized detail, and the code any coded failure carries (`PartCallError.init(coded:)`) |
| `BoardDocument.swift` | A board kept as a `.board` Make piece: one JSON document of elements, read, changed and written whole |
| `BoardGeometry.swift` | Shared board frames, hit testing, spatial reading order, containment, anchors and camera transforms |
| `BoardPainter.swift` | Shared SwiftUI painting of a board in board points, using a host palette |
| `BoardPaper.swift` | A board's colours in the light, as they are printed: one value for each named fill and line, and the palette a board is drawn on paper with |
| `Color+Hex.swift` | Fixed and appearance-aware SwiftUI hex colors |
| `ContextFillPresentation.swift` | `ContextFillPresentation`: context usage share of a session's window; missing measurements remain unavailable |
| `ConversationHand.swift` | `ConversationHand`: the one owner of what the user holds in a conversation (`InHand`), shared by every window that shows it: what was taken last, whatever it was, until another is taken, it is let go or a send reserves it; a name held on a live face (`FaceAttention`) is held here too and either one's letting go lets go of both; `HandTake`: what one press of a send took out of the hand, there for no other send, gone once it went and back in the hand when it was refused, or dropped with neither said, unless something was taken since; and `ConversationHands`, one hand for each conversation and each ask bar, every one of them letting go of a Desk question once it is answered from any |
| `FaceActionButtonStyle.swift` | SwiftUI action button appearance and press state, each giving under the press like every button (`gives`): a filled one, the plain chip a row's lead action wears, or a quiet word (secondary ink, the door's hover wash on hover and the chip's wash on press) for the rest, wrapping at accessibility text sizes; an unfilled one takes the style's `lever` look when the door supplies one; `faceQuietButton()` gives a face's own quiet control that look on the Mac and leaves the phone's automatic button, so a tap on its List row still fires it |
| `FaceArrivals.swift` | `FaceArrivals`: what a face was given and what it draws of it (`GivenFace`), and the one place a change to what is drawn is named, a row matched by its own id wherever it now stands on the page, unless its address says it is another thing (`Row.same`): arrived, moved, changed or left, and whose doing it was (the user's when an act of theirs began or ended since, or only what they folded changed). The user's goes in at once; the world's waits while a finger or the pointer is pressing there and the newest goes in when it lets go, except in a pane, whose words are asked about as they were shown. A first draw, another session, a page out of sight and what Find leaves move nothing in sight, but which row went where is worked out every time, so what is held for a row follows it. In a list, whose rows move only in the change that made them, what is given goes in inside its own animation |
| `FaceAttention.swift` | `FaceAttention`: what the user points at in one face, held by its page session so it lives through redraws and goes with a pane: a canvas name explored independently of the question until Ask attaches it by showing, the name under the pointer or keyboard focus (and, on a chart, its link and the reading there), else the one a click holds until another click, a click on empty ground, Escape or a version without that name; what is held is told to a pane's body, one telling at a time in order, and, when a person's own press or key held it, is what the conversation its door speaks in has in the user's hand (`ConversationHand`, `FaceDoor.hand`), or the very thing its owner says that name is (`asks`, a charted table's row), let go there when the face lets go; the drag a mark is held by, which Escape ends first; and `FaceAttentionGround`, there only while something is held: empty ground whose click lets go, and Escape in its window |
| `FaceBeside.swift` | `FaceBeside`: a list and the thing opened from it, the one shape every page opens an item in: beside the list where the page is wide enough for both, over it where it is not, told by the width on the first frame; the list is the same view in the same place either way, so it stands where it was when the item closes; the item has its own scroll and a Close that stays, Escape closes it from either side, and it takes the keyboard only when the user opened it (`takesFocus`); it comes and goes on a snappy spring (a cross-fade under Reduce Motion) |
| `FaceBesideOrBeneath.swift` | Placement of a row title beside or above its inline group or its choice: each part's own width measured once, its plan for a proposed width (beside or beneath, each part's offer and size) made once and held until the parts change, and each part placed by the plan of the proposal it is placed with, so the offer it was measured with |
| `FaceCanvasHand.swift` | The user's hand on a drawing: `FaceCanvasControls`, the number controls its marks move, every value sent through the pane's own setter (`FacePageSession.drag`: live and one at a time where a slider is, once on letting go where it is not), and `FaceCanvasHand`, the mark held now: it stands on the control's steps under the finger, a turn adding up each change of angle, and after it is let go only until the last write is answered and that answer is drawn, when the drawing is the truth; goes back to the value it had on Escape, sends nothing more when its mark is gone, and steps from the keyboard and VoiceOver |
| `FaceCanvasOutline.swift` | The visible paint of one canvas mark in its own units: its shape or line as it is drawn, filled only where the face fills it (a text's measured lines, a symbol's or picture's box), cut by the clips it stands under, and how far a point is from it |
| `FaceCanvasPainter.swift` | Paints a canvas scene at its drawn size with no scaled context, so text and symbols resolve at the size they show, its primary, secondary and tertiary the surface's own foreground levels (secondary and tertiary the door's quiet ink where it names one, so the HUD's third level is never fainter than its second; a colour the paint needs as a colour, for a glow, shadow or gradient stop, the door's lead ink for primary), a picture drawn upright through Core Graphics with its rows set top down, `good`, `warn` and `bad` the door's calm, trouble and bad inks; at a small scale no drawn stroke thinner than 1 point, no dot-sized shape (both sides above 0 and under 3 points) smaller than 3 points across (grown about its centre, a zero-width or zero-height shape left as it is) and no symbol under 8 points, the family's named inks (`grid`, `rule`, `track`, `calm`, `attention`, `series1` to `series12`) the same inks the drawn primitives wear, raised under Increase Contrast, and `accent` the primary ink: groups placed, rotated, scaled and clipped (a clip may fade along a line), a text kept to its width by truncating or shrinking (that fit kept in a store the painter is handed, for the words, font and size it was found at, so a settled moving text finds its fit once per scene and size, not each frame; a gradient text still measures its bounds each time it draws) and its broken lines one pitch apart, a path's lines, quadratic and cubic curves or a smooth curve through its points, each item's shape, paint or gradient, glow, shadow, blur, blend, dash and motion (a drift moving, scaling, turning and fading it between its drawn state and another, the spin and drift sampled once and shared with what is touched) at one moment, a mark in the user's hand standing where its control's value puts it, everything not about the name pointed at receding but still readable, a text's named words over a quiet dotted line and on a ground while pointed at, and an image drawn from the still it was handed (contain or cover, clipped to its corners; a quiet named box in the quiet ink while it loads, and one saying why when it is refused or failed to load); under Increase Contrast its words draw whole and nothing drawn is fainter than a quarter |
| `FaceCanvasReading.swift` | The original words and names of a drawing in group order, keyed by the marks in the scene. Exploring a name is separate from asking about it. Both the drawing and its reading use the same question, held in the conversation or the phone draft. The reading is drawn for VoiceOver and at accessibility text sizes; elsewhere the phone offers only the question about a chosen name |
| `FaceCanvasRun.swift` | One run of a canvas scene in its own Canvas, drawn again only when its version, its look (the inks, contrast, stills and the name pointed at) or the hand on one of its own marks changed; a live one on a timeline, on the main thread through a glide and off it after, its texts' width fits kept between frames once it is not gliding |
| `FaceCanvasScene+Rolled.swift` | A changed number in a canvas text as it rolls from its old figure to its new one, its decimals, grouping and sign kept; words that changed any other way do not roll |
| `FaceCanvasScene+Touch.swift` | What a canvas scene means under a hand: its marks read flat, back to front, each with its identity, its place, its visible paint (cut by every clip it stands under) and what it, or the group it stands in, asks, moves and is about, the innermost meaning winning and a mark that moves a control never asking, a text's named words as marks of their own in front of it; the mark at a point (the frontmost whose paint is there, else the nearest visible paint within the generous reach; one leaving, faded out or clipped away never); and the stops the keyboard and VoiceOver move by, one per asking mark, per control in a mark's hand and per name, from that same paint, worked out once per version where the marks come to rest |
| `FaceCanvasScene.swift` | One version of a canvas as the one list of marks everything reads: each node has its own identity (its id, or its path of positions and kinds) and was matched once to the mark it was, so it rests, glides from that, enters or leaves; at a moment it gives the marks as they are then (scalars sprung from old to new, a changed number rolled, other paint and text cross-faded, a mark whose control is in the user's hand standing where the hand put it); and it splits once into runs in drawing order, still, gliding or moving (what only glides stands apart from what moves on, so it is still again when it has arrived; a plain group whose own place did not change is split at its children, so only what changed is drawn again; one that blends goes with everything under it when anything there is live; past eight runs the neighbours that cost the fewest still marks a redraw are joined) |
| `FaceCanvasText.swift` | A canvas text kept no smaller than the system small size, or its own size if that is less, when the room scales its drawing down, measured in its own font (size, weight, design, steady digits, tracking) in canvas units: the lines a text with lines above 1 breaks into within its width (its own line breaks kept, each line at the last space that fits, else mid-word, the last line holding the rest of its own paragraph, marked with an ellipsis when later paragraphs do not fit, to be cut where it is drawn) and the pitch between them (its font's line times its leading), broken once for its words, type and width and kept; and where its lines stand, and the runs in them with a name of their own, which is what is touched |
| `FaceCanvasTouch.swift` | The one hand over a canvas: a press holds the mark under it as it was at the real touch-down, its identity and all it means, and before it takes a control, asks or holds a name it finds that same mark in the drawing as it is now; a drag moves the control its mark holds and one that could not starts nothing, a click on empty ground lets go of what was held, and the pointer points at a mark's name and wears its label, also when the mark moves under it; under it (`FaceCanvasStops`) what the keyboard and VoiceOver reach, one quiet element per stop kept by its mark's identity, an ask pressed, a name pointed at and held, a control stepped with its name and value in words; on the phone a tap points or holds and a drag begins only on a handle |
| `FaceCanvasView.swift` | A canvas block drawn with SwiftUI Canvas, scaled down only to fit its width, never for its height, on its section's leading edge (one with a stretch line widened to the room it is given instead of sitting short of it), its texts with lines broken into the room they take: one `FaceCanvasScene` per version, matched to the marks on screen when it came, drawn in its runs one over another; a still run is drawn once for its version and look and not again by a glide, a hover or a drag elsewhere, a live run on a timeline that runs only while something in it glides or moves and the block is seen (its window shown and uncovered, its page shown, and the block scrolled into view), off the main thread, and the scene is split again once the glide is over, so what only glided is still; everything not about the name pointed at recedes when the drawing has that name; read in full in group order through FaceCanvasReading, drawn under Increase Contrast with its words whole and nothing fainter than a quarter, settled at once when Reduce Motion comes on mid-glide, touched through `FaceCanvasTouch` over the same scene when a mark means something, its images' stills held while it shows and handed to the painter as they load, fail or arrive, and the door's inks and quiet ink handed to the painter |
| `FaceCellGrid.swift` | `FaceCellGrid`: a chart's `cell` mark drawn by the face itself: square cells on one pitch fitted in the same layout pass to the width it is offered (10 to 44 points, scrolling sideways when even 10 runs past it), on even 1.5-point gutters with the family's corner (smaller on small cells), each an opaque step of `FaceTone`'s lightness ramp from near the door's label plate to the inks' first series hue at full (each value's place found after scaling by the largest magnitude, so huge values never overflow, and every cell full when all values are equal), a missing value an empty cell outlined in a faint rule rather than filled, each row's name on the leading edge beside its row in the caption type and quiet ink (read with its row's values), the column names beneath every column or every few as their widths allow, and beneath them, held to the grid's own width, the ramp from the lowest value to the highest with the y's name and the x's name at the trailing end, on two lines when one would not fit |
| `FaceChartBands.swift` | A chart's uncertainty bands, drawn behind its marks inside the plot: each series' points that carry a band, in their given order, joined into runs that break wherever a point carries none, so a band never bridges a stretch with no declared low and high; a run of two or more points a faint wash of its series' ink between its highs and lows, a lone banded point a whisker from its low to its high with short caps in that ink; positions read from the chart's own scales, held inside the plot, hidden from assistive tools since each mark speaks its own band |
| `FaceChartEnds.swift` | A chart's direct labels: each series named at the end of its own line, the name in medium caption type (cut at the end past 40% of the plot's width, the line itself speaking the whole name) on the label plate behind a short stroke of its own ink and dash, its trailing edge at the line's last point and its foot a small step above it, or its head a small step below it when above would leave the plot's top (so a name never rises into the axis title); each label measured as drawn at the current type size and shown only when every series has a drawable end and every label lies wholly inside the plot clear of every other, else none shown and the chart told so, so it draws its key beneath instead; hidden from assistive tools |
| `FaceChartGrip.swift` | A chart rule's label moves its slider through the same hand as a canvas mark. The proxy gives the travel of the whole control on this plot once at pickup. Only the label takes a drag, arrow keys and VoiceOver steps. The live chart follows the hand until the pane answers. |
| `FaceChartKey.swift` | A chart's key, drawn by the face rather than Swift Charts: one entry per series or part, each its swatch drawn as its mark (a symbol for a point series of several, a line on its dash for a line or area, an area's wash under that line, a dot for a sector's part, a block for a bar) in its own ink beside its name in caption type and the quiet ink and, for a ring's parts, its share with steady digits; across in one line where it fits, else down; an entry with words of its own (a part worth 0, which has no slice to speak) one accessibility element saying them, every other entry hidden from assistive tools, since its mark already speaks |
| `FaceChartMultiples.swift` | A line or point chart's small multiples (`multiples:true`): each series its own small chart in rows of equal cells, each cell at least 132 points wide after the row's measured scale column and the gaps (columns: the most that fit, at most 4; a count that divides the series evenly when one fits, so 2, 3, 4 and 6 fill whole rows; else one column for 3 or fewer; else the fewest rows that fit, the series spread over them as evenly as can be, the longer rows first, so 7 in rows of 3 read 3, 2, 2 and in rows of 4 read 4, 3; a shorter row keeps the cells' width), every one on the same y scale (every series' values and bands and the references' heights) and the same x scale (on a numeric x one extent over every series and reference, a single x widened so it keeps its place; on a labelled x every label of every series in first-seen order, so the same label lines up in every cell); the x kind read from the points, else from the references' x, so a labelled reference on empty bound series still draws; each headed by its name in the family's label (cut at its end) and, at its trailing end in the door's value type, semibold and primary and never cut, its value at the pointed x, or "none" in quiet caption when it has no point at that exact x, else its latest value (at the greatest x on a numeric x, the last given on a labelled one); drawn as a line in its ink (the lead ink, its picked hue, or grey beside a highlighted one) with a point where the series has one point, or as points, its uncertainty bands drawn by `FaceChartBands`; the chart's reference lines, bands, x lines and x ranges drawn in every cell, the labels the agent gave them set by `FaceChartNotes` so none sits on another; faint gridlines at the shared scale's ends unless the chart says grid:false, and the scale's two ends once per row beside its last cell in quiet caption, each stated exactly as a reading is and centred on its gridline, the pair spoken as the shared scale from one to the other; no x axis; the pointed x (the nearest x any series holds, shared with the chart's link) a rule in every cell; each mark speaking its series, x, y and band |
| `FaceChartNames.swift` | A chart's names indexed once for each version of it (`FaceChartIndex`): every name it has, the x a named point stands at, the x its words say and what each series is about there; and `FaceChartShade`, how far each mark recedes while one of those names is pointed at, worked out once a drawing |
| `FaceChartNotes.swift` | A chart's reference labels, placed by the face rather than Swift Charts so none sits on another: each reference's label (its words, else its value or ends; in small multiples the given words and movable labels) in medium caption type in its tone's ink (quiet when it names none or `secondary`) on the label plate, cut at the plot's width, a callout's above its dot (else below it), a line across's above it at the plot's leading edge (else below), a band's inside its top trailing corner, a line up's and an x range's at the plot's top over its x; each measured as drawn and set at its first spot inside the plot clear of every label already set (callouts first), else on the next free row of the plot, else at its own spot; only the grips stay up while the pointer rests, with keys and VoiceOver on the same slider |
| `FaceChartPointing.swift` | A chart in its face's one attention: `FaceChartPlot`, where a chart's own proxy last drew its plot and every point of its series in it, stacked and grouped as the marks are, and what is under a point there (`FaceChartSpot`: a reference's own mark, else the nearest point or line of the plotted series by both x and y, else the band it lies in); `FaceChartPointing`, the exact endpoint or reference, its written value, column and drawing under the pointer told to the attention with the chart's link, and a keyboard and VoiceOver stop per name or charted cell behind the chart; and `FaceChartSense`, that spot as the pointer moves, held with its link and x by a click or tap, a click on nothing letting go |
| `FaceChartScale.swift` | `FaceChartScale`: the chart family's numbers that never overflow: an extent over the finite values given (halved gaps before subtracting, so a bar's half-step padding stays finite; a single value widened by a hundredth of its size or by 1, whichever is larger, every end held to the largest finite number), x ticks at a round step chosen so the labels drawn (the last x among them) never number more than asked, and the nearest of a chart's x values to a pointer, so a cursor rests on an x the data holds |
| `FaceChartView.swift` | A chart block drawn with Swift Charts in the family's inks on the door's caption type: smooth round-capped lines, each series after the first on its own dash (eight patterns, none repeated), rounded bars stacked, grouped or normalized on a zero baseline in the rule ink (stacked segments on one width parted by a thin seam in the label plate), areas fading down under their line (several stacked at a weight whose every boundary carries its series' line on its dash, grouped ones as a wash under each line), points each series in its own symbol, a series' uncertainty bands drawn behind its marks by `FaceChartBands` on a line, point, single or grouped area chart, a series' last point marked and a lone series' last value labelled on the label plate (the y scale padded to hold it inside the plot, so it never meets the axis name above), a sector ring of parts with its total on the door's figure type over its words in caption type, the pair centred in the ring and scaled down together by one factor when it would not fit inside the hole, its key beside the ring, or beneath it when the block is under 320 points wide so the ring keeps the width, a part worth 0 kept in the legend and the domain without a slice, a cell grid handed to `FaceCellGrid` and a line or point chart's small multiples to `FaceChartMultiples`; one series in the lead ink and several, or a ring's parts, in the inks' series palette, a series' picked ink (1 to 12) its palette place, a highlighted series keeping its hue on the full stroke while every other steps back to the muted greys (alternating two strengths, each 3:1 or more) on the fine stroke, its own dash and seams, drawn last only where nothing stacks, so stacked and grouped data keep their order; `accent` drawing in the lead ink and only good, warn and bad in their status inks; only horizontal gridlines, in the faint grid ink, and the zero line in the rule ink when the values cross it; tick labels with steady digits held off the plot, each given one place finer than the smallest step its axis can take (large numbers in short form only while that keeps them apart, years plain), a numeric x labelled at a round step chosen so its labels (the last x among them) never number more than asked or than one per 56 points of the block's width, a labelled x asking Swift Charts for about that many, each axis's name at its own end of its axis, every secondary word in the quiet ink; several lines (or grouped areas) named at their own ends (`FaceChartEnds`) while every name fits, else, or where the legend is asked, the key (`FaceChartKey`) beneath the plot; a numeric x spanning the data's and its references' extent through `FaceChartScale` (never overflowing) with its last x labelled, reference lines, bands, x ranges and callouts (a dot at the point), their labels set by `FaceChartNotes` so none sits on another and only movable labels stay up while the pointer rests; the pointer resting on the nearest x the chart holds, that one x shared through the face's `FaceAttention` with every chart naming the same link, or the x a name pointed at anywhere in the face stands at, what is not about that name receding, each showing a rule there with each series' value and band at that exact x on the plate at the plot's top inside it (or "no reading here"), a chart with no point at that x saying so on the plate; every value a reader asks for the exact value, or, when the chart's source wrote its values and places down (`FaceChartWords`), those very words, its axes in the same unit, its x labelled at the places it holds and a missing value a gap in the line; a ring's parts spoken with their share and a part worth 0 spoken from its legend row; non-finite values left out, and when nothing remains "Nothing to draw yet", inside the plot under the chart's own reference lines and bands when it declares them; changes easing on the door's glide (still under Reduce Motion), one stale note beneath when a bound read is stale; set from the block's top when a levelled row of columns makes the card taller |
| `FaceChartWords.swift` | What a chart's source wrote down, said by the chart in those very words: each value's own words by series and place, each numeric place's own words, the order its named places stand in, the unit its axis is labelled in, and which of its places are labelled so none meets the next |
| `FaceCollectionView.swift` | Session-held collection continuations, nested item reads (an item read again keeps the reading it has on screen until the new one is here, and releases it then, or when that read fails or is stopped, so an older reading never answers for it; asked with other words it stays drawn, lit by the words it was read for, until theirs is here; the first reading of a collection goes on to the row the user's place names when its first part does not hold it; a collection whose source changed and could not be read again keeps only what the new source says) and a page's list with the item chosen from it (`FaceSelectionView`, in `FaceBeside`): the choice is the session's own (`FaceRecord.open`) unless the page supplies it, a row's link to its own page chooses that row, a chosen row that leaves a whole list gives way to its neighbour, and what a page's search found covers the list, which stays built and in its place beneath it |
| `FaceControlLook.swift` | The look of a face's own controls: on a page drawn in the house hand (`facePageKit`, the Mac only) a typed field on the hover wash with a grid-ink rim and a rail-ink focus ring, a switch in the primary ink (solid with its knob cut through when on, hollow with a rim and a lit knob when off, so on and off part without colour; spoken and worked as the system's switch), a required choice of four or fewer flat options (on a row whose call stays put, `faceStaysPut`, the system's segments instead, so a press sends exactly the system's one call) as words on a quiet track with the chosen one on the rail ink (3:1 or more on the track, raised under Increase Contrast) and its word cut through, one keyboard stop whose arrows move the choice the way the track reads (the first arrow on an unset choice picks the near or far end) and a tap on the chosen one sends nothing, and any longer or nested choice the face's chip menu; elsewhere the system's field, switch, segments and menu; in either look, on either device, a choice whose segments are wider than all the room its row has is the menu instead; the phone's switch on the door's `on` track ink when on rather than the inherited tint |
| `FaceDetailLines.swift` | A row's detail on its own full-width lines in the door's detail type and quiet ink: whole as written, never folded or cut, unless the row may be rearranged (`folds`); then to two lines (its lines joined into one run, or kept as they are when the row is whole) and truncated at the tail; only when words are hidden a quiet chevron beside the last line opens the whole detail as written and folds it again, held open by the page's session under the row's item so it stays open when the row is built again, measured at the width it is given; a detail that holds the words Find is looking for is open while it does, the user's own fold untouched, with them washed where they stand (`FaceFound`); the row's spoken label already carries every word, so the chevron is not spoken |
| `FaceDocumentView.swift` | Held document reads, with the names a markdown one was found to hold, and the shared read-only TextKit view, its text on the same left edge as the rows around it (no side inset, no line padding), as tall as its text up to 480 points, markdown with its headings, lists, quotes and code blocks drawn, selection, Find and Copy |
| `FaceDrawing.swift` | `FaceDrawing`: a page's drawing, held by the page's sessions across visits: a row whose act the user is still waiting on, or has just heard is done, stays where it stood though it has left the page (`keep`), unless the same row stands elsewhere on it (`left`), and each section as it was last drawn (`FaceDrawn`, one value kept while nothing it is made of changed, so its view is skipped), and in a section that changed only the changed top-level rows drawn for this door again; one pass over a changed section gives its lines in order (`FaceLine`), the rows the keyboard walks, its controls, the rows whose items are read, its document and what Find matched; Find, the page's or the chat's, opens the folds that lead to a match without touching the user's own, and the page's leaves out the rows with none, what is matched, drawn and read all from the same lines, a page's tools (`tools`) left as they are; a list is cut to eight with a More line only where a conversation or the phone draws it (`FacePageSession.cutsRows`); each trailing control's measured width, let go when its row no longer holds one; and the width its pages last measured (`FaceColumn`) |
| `FaceEscape.swift` | What Escape does in a window, decided in one place (`FaceEscapes.press`), nearest first: a thing being dragged goes back, an open find closes, then the field typed in has it, a character being composed or an open list (`FaceEscapeUser`), then what is held is let go; one key monitor for every window; what is held or open says so by a `FaceEscape` in its window, heeded where its holder `listens`; a window that has more for Escape to do (`FaceEscapeWindow`, a HUD pane, which folds last) hears the key itself and asks here first |
| `FaceFence.swift` | The gates on the house hand (`facePageKit`). `keepsMain`: what keeps main's drawing exactly, untouched by the house look: Trust, the Inbox, a single item's sheet and the approvals list; a protected form or a secret field's section, and any section holding such a row; a row that, under it or in its cells, opens an approval or carries an approve or reject answer or an ability's approval (by its id, its call's verb or an interaction card's answer). `staysPut`: what the house look may restyle but never rearrange, a row (or a section with such a row, or a form submit) carrying a destructive action, an action that neither calls nor opens, a control without a call, or an action's or control's call the body did not mark `plain` from its catalog (an unmarked call, the default, carries authority; a row's ask is the user's word to the agent and never counts). And what a row's own press may do: `follows`, an action that opens something or whose call the body marked `looks`, never a destructive one or one that stands aside; `capsule`, a flow row drawn as one button because it opens, follows, or is named for its act, so any other act is drawn as its own button beside the row's words |
| `FaceFilterPlace.swift` | Where a page's one filter field stands when its heading scrolls: over the gap the heading keeps for it, moving with the scroll, and at the top of the page with the scroll beginning under it while it is typed in or holds words; the same field throughout, so taking its place at the top never takes its focus |
| `FaceFoldRow.swift` | `FaceFoldRow`: the one fold row every folded section and any page's own fold draw: its title in the door's row title type at the row's height and insets, a chevron that turns as it opens, the door's hover wash outside a list, the toggle on the shared motion, and a heading with its state spoken as open or folded; the card around it is the caller's |
| `FaceFormView.swift` | Shared public and protected field drawing (each field's control drawn by `FaceControlLook`, a protected form always in the system's look; a protected form whose host draws its actions draws its secret field as the sheet's hero, full width and 36 pt tall with a visible focus ring, puts focus in it, leaves Return to the host's default button, and draws nothing while it has no field and nothing to report), validation and retained form settlement (main's drawing where the form is not in the house look: a protected or secret form, the phone, and every section `FaceFence.keepsMain` keeps; in the house look, `look`, the outcome said once as a row's is (`FaceActOutcome.said`), its words only when they say something else, a reason a field error already gives drawn only at the field, and refusals, field errors and an unresolved act in the trouble ink), a form refused by its own validation or the owner scrolled to its first wrong field in the order drawn with the caret in it and the field and reason spoken, and whether a form holds edits not yet submitted |
| `FaceFound.swift` | `FaceFound`: Find's one rule for a row (the words asked for, in its title, its detail, its value or its inline cells' titles, each by itself: `holds`) and the wash behind those words where the row draws them, the text that holds them drawn whole; a section hands its rows the words it was matched by as `faceFinds`, or the words a search outside it was read for (`faceLights`, from the reading's own request: the whole phrase, or each of its words where the phrase is not); where the chat's Find holds the row (`findMarks`) its own marks stand instead, and the text that holds the found place is drawn whole |
| `FaceGaugeBar.swift` | A gauge's `bar` form, a bullet bar across the block's width: its label in the family's label and, on the same line at the trailing edge, its figure and unit (steady digits, rolling on change) over its state word in the state's ink; a 12-point track in the family's track ink with each zone a stronger band of it (critical stronger than warn) and, beneath the track, the zone itself drawn as warn a dashed 3-point line (from its line to the critical line, or to the worse end) and critical a solid 4-point line (from its line to the worse end) in the trouble and bad inks, a rule in the rule ink down through the track to that line where each zone begins, so the zones part by weight, pattern and place as well as hue; the value a 4-point round-capped bar along the track's middle in its state's ink (a dot above 0, nothing at 0); the target a 2-point primary rule across the whole track with "target" and its exact value beneath it, measured and centred on the marker but held inside the bar's width, wrapping on its own line rather than ever being cut when it is wider than the bar; the range's ends beneath at the two ends unless it is the plain 0 to 100 percent; the outside note and stale note as the dial has them |
| `FaceGaugeView.swift` | A gauge block, a drawn instrument in its form: `bar` handed to `FaceGaugeBar`; otherwise its label in the family's label above a dial (as wide as it is given up to 176 points; a three-quarter ring open at the bottom, or with `ring` a full ring from the top): a round-capped track in the family's track ink, on the dial eleven one-point ticks inside it (the two ends and the middle longer, in the rule ink; the rest shorter, in the faint grid ink), its warn and critical zones told apart from each other and from the track without hue (outside the track, warn a dashed 3-point arc from its line to the critical line, or to the worse end when there is none, critical a solid 4-point arc from its line to the worse end, toward the start with low_is_bad, in the trouble and bad inks; the track itself stronger inside each zone, more in critical; and a rule across the track where each zone begins), its target a 2-point primary marker across the track and out past it, with "target" and its exact value in medium caption type printed in the centre under the state word when that line, measured, fits the hole and the type is not an accessibility size, else on its own line beneath the dial, wrapping rather than ever being cut, the shown, rounded value's share as the gauge reports it (each place found after scaling the range by its largest magnitude, so a range whose width overflows still places it) as a round-capped arc in its state's ink (the lead ink while normal, the trouble ink when its exact value is at or past its warn line, the bad ink at or past its critical line; a dot above 0, the arc hidden at 0, never past the end), its figure and unit centred in the ring on the door's figure type with steady digits over its state word (its zone's name, Normal, Warning or Critical by default, in the state's ink, medium caption) when it has a line or named zones, both fitted to the hole, the range's ends under the dial's two ends (under the ring as one line) unless it is the plain 0 to 100 percent, a plain note when the value is outside its range, the arc easing and the figure rolling on the door's glide (still under Reduce Motion), its track and ticks stronger under Increase Contrast through the family's inks, the figure, arc and word in the quiet ink when stale unless contrast is raised, and one spoken line with its state and its target said exactly; set from the block's top when a levelled row of columns makes the card taller |
| `FaceGroupCells.swift` | Adaptive inline group layout and width-only marker |
| `FaceInk.swift` | `FaceInk`: the one hand every drawn primitive shares, resolved from the door's inks, its named quiet ink and the contrast setting: the lead ink, the quiet ink every label, tick and secondary word wears at its full strength (the door's named quiet ink, else the secondary level), strokes drawn from the door's named quiet ink, else the primary ink, at fixed strengths raised under Increase Contrast (the rule a baseline, axis tick and reference line draws in at 45%, 75% raised; the rail a timeline runs on at 60%, 85% raised; the grid behind data at 13%, 30% raised; the track a meter or gauge runs in at 16%, 34% raised; the muted inks the series step back to beside a highlighted one, alternating 50% and 70% (62% and 82% raised) so neighbouring muted series part from each other and each keeps 3:1 or more on the light and dark card), the label plate, the status inks, the series hue by palette place, and the canvas's named family tokens (grid, rule, track, calm, attention, bad and series1 to series12) as those same inks; the family's measures (a 2-point data stroke, a 1.5-point fine stroke for rings, a half-point hairline, a 1-point rule, a 7-point dot, a 3-point mark corner and a 4-point label chip corner); and the two words it sets: a block's label (caption type, medium, quiet ink) and its plain words for nothing to show (detail type, quiet ink) |
| `FaceLit.swift` | `FaceLit`: the row a link or the page's own line went to glows once, in the ink of what waits on the user, and dims; `FaceSought`, what is gone to: a row by its id, a setting by the row whose call sets it (`row(setting:)`, for a door that draws it elsewhere); and `line(to:in:)`, the drawn line that holds it and the lines it stands beneath |
| `FaceMeterBar.swift` | Visual share-of-whole meter in a row: a round-capped run in the row's ink on the family's track (the quiet ink, stronger under Increase Contrast), at least a dot above 0, nothing at 0 or when the share is not a number, starting where its start says, every share clamped to the whole so nothing undefined reaches a frame |
| `FaceNamed.swift` | What a face draws of a thing with an `about` name outside a drawing: the quiet ground behind it while its name is pointed at (`FaceNamedGround`), the target over it that a pointer, a click, the keyboard and VoiceOver point and hold with, and that VoiceOver can ask about where the name is a thing to ask about (`FaceNamedTarget`), and the two over a block, or over the lines of a grid whose cells say which line they are, the names in its words over the lines' own |
| `FaceNamedText.swift` | A markdown document's named words (`[the spike](about:spike)`) in its TextKit view: the link taken off the text before links are sanitized and kept as an attribute of the face's own under a quiet dotted line, so it is never a web link; where each name stands, found once for each text, so a new name redraws only the words that lose or take the ground; and the text view that points at the words whose glyphs are under the pointer and holds them on a click or tap, everything else in it as it was |
| `FacePageScroll.swift` | A page's one scroll: `FacePageFrame`, what a door supplies around it (the column its pinned strip stands in, the dress on the scroll view, the column its content stands in, and the lines before the first section), so a `FaceView` given one keeps its find field and the tools it opens with above the scroll and only the rest scrolls, or, where the door pins nothing (`pins`), scrolls them with the rest under the heading it supplies (`head`), the find field staying at the top while it is typed in or holds words (`FaceFilterPlace`), the same scroll while the page waits, reads, grows or fails; `FaceScroll`, the reveal of a row by its item handed to its rows (`faceScroll`), which also makes their stacks lazy; and `FaceMarks`, where the rows and blocks built now stand in the page and the one line everything else moves around: the item at the top and how far into it, or past its end, taken from the user's own scrolls and choices and written in the page's record (a page they have not yet touched stays at its top and keeps no place, however it is laid out or resized); a change of their own starts from where the page then stands and leaves the line where it comes to rest; when rows come, go or grow above it or the width changes the scroll is moved by what it moved, an item that leaves hands the line to the nearest one still there without moving it, and a page shown again seeks the line its record kept, an item not built yet revealed first; while a change of the page is settling (`settles`) what the scroll moves by is handed to `carry`, so the row being read stands still under the user's eye as the others move |
| `FacePassage.swift` | How a row of a page comes and goes (`FacePassage`): one that moved sets out from its old group toward its new one and comes into the new one from where it stood, one that is new or gone fades; and what keeps the row being read still while others move (`FaceCarried`): the scroll is put where it will rest at once and the page is drawn off by what it moved, closing on the very spring the rows move by |
| `FacePress.swift` | `FacePress`: whether a finger or the pointer is pressing on what a face draws, and what waits for it to let go: on the phone a recognizer on the list that only listens (it never wins, delays or cancels a touch); on the Mac the pointer over the face with a button down, looked at as the main run loop comes to rest and only while something waits |
| `FaceProtectedForm.swift` | Transient secret fields use named native receivers outside page edits and retained operations; a host may draw the form's actions and its close through a `FaceProtectedFormHandle` while the secret still travels only through the form, and that close waits while a write is in flight or unconfirmed |
| `FaceRowLine.swift` | A row's line laid out in one pass the way a stack with fixed spacing lays it out when one part fills: every other part, in order, is offered an equal share of the room still left and keeps what it takes, and the filling part (the first, or the last when `fillsLast`) takes the rest; each part is measured once per proposal and placed with the very proposal it was measured with, its offers and sizes held until the parts change, so a row never measures a part at nothing and at infinity to rank it and a nested line is never fitted again to be placed; centred across, or top-aligned when `top` |
| `FaceRowNote.swift` | `FaceRowNotes`: what the window itself has to say under a row, one owner handed to a face's rows by reference so no row draws again when nothing is said; `FaceRowNote`: that line inside the row's own insets, or for a flow of pills once on its own line under them |
| `FaceRowView+Act.swift` | `FaceRowAct`: what a `FaceRowView`'s parts do, read live when they do it: open the row's link (the row noted in the session as the one touched, so a refusal is said on it), do the row's one deed (`deed`: open, else unfold, else its lead action where `FaceFence.follows` it, so a press on a row never writes, sends, decides or removes), press a pill's own button, perform an action (a destructive one, one that carries its own question, or a control whose call asks to confirm, only through the user's confirmation), set and step a control, drag a slider live, submit, cancel and copy the row's words; record its trailing control's measured width in the page's drawing; and the action and Cancel buttons its parts draw |
| `FaceRowView+Actions.swift` | A `FaceRowView`'s actions: the strip (`FaceRowStrip`: every action in main's order and emphasis on a wrapping line for a row held in place, the answers and More for a whole row, else as many answers as fit and the rest in More, the lead in the door's answer ink only where it answers what the row asks), the More menu (`FaceRowMore`), the slot in the status (`FaceRowSlot`: the strip and, while an act waits, the wait beside it) and the wait with its Cancel, whose place the check takes when the act is done (`FaceRowPending`) |
| `FaceRowView+Exposure.swift` | The finished pieces in full view on an active Today or waiting card, reported on a press or when the reader leaves |
| `FaceRowView+Fields.swift` | A `FaceRowView`'s fields outside a pill (`FaceRowFields`): a title beside or above its inline group, or the row's words (`FaceRowSpoken`), the action strip or slot beneath when the row keeps it there, and a timeline's connecting rule; the row's words in either look in one structure, so the status and a control in it keep their identity when the section's look changes: the title (`FaceRowKitTitle` in the house look, else `FaceRowHeading`) and its status on one line, or in a narrow row the status beneath, and a choice beside its title when both fit whole, else on the line beneath; in the house look, and on any page (`facePage`), the detail on its own full-width lines (`FaceDetailLines`, folded only for a row that `moves`, or on a page kept from the house look one that carries nothing to decide, whole for the rest, so what a switch or an act does is never cut), a typed field on a line of its own, measured there, and a wait with its Cancel wherever the row has room for it, beneath when it has none; and the title with its marks and detail (`FaceRowHeading`) |
| `FaceRowView+Item.swift` | A `FaceRowView` line as one focusable item (`FaceRowItem`: its context menu, unless its words are selectable text, its spoken actions and its keys: a click, Return and VoiceOver's press all do its one deed (`FaceRowAct.deed`), a click anywhere on it on a Mac page and on its words elsewhere (`FaceRowPress`), a drag or its menu takes it out of the page where a window can hold it (`FaceRowLift`), arrows move and disclose, Space flips a switch, Command-C copies; a swipe on the phone), its surface over its settled act and the window's own line about it (`FaceRowContent`), the surface itself (`FaceRowSurface`: a flow's pill, or the framed fields with the hover band and, on the Mac, the hover actions floating in an overlay that is always there, so the fields keep their identity), the floating wait only for a row with an inline group or no words; the floating chip (`FaceRowFloat`), the fields or selectable words (`FaceRowBody`) and a flow's plain pill (`FaceRowPill`) |
| `FaceRowView+Kit.swift` | `FaceRowView`'s house-look parts, for a row `FaceFence.keepsMain` does not keep on a page that draws it (`look`): the title with its marks (`FaceRowKitTitle`), and a tool strip's pill (`FaceRowKitPill`) as the lead chip or a quiet word with its wait and Cancel beside it |
| `FaceRowView+Outcome.swift` | `FaceRowOutcome`, a `FaceRowView`'s settled act beneath a row and each of its group cells: where the row is not in the house look (`look` false: the phone, and every row `FaceFence.keepsMain` keeps) a refusal or failure in the door's bad ink with its field errors and an unresolved act said plainly with a Check button; in the house look each thing said once (`FaceActOutcome.said`): the failure's own reason unless a field error already gives it, else for an unresolved act "Not sure that went through. Check before trying again." or "Not finished yet. Check before trying again.", in the trouble ink for a refusal or an unresolved act and the `bad` ink for a failure after known effects, its words only when they say something else (a second "Not sure that went through." never), every field error, and Check while unresolved; an Undo while the act can be undone, a pill's reason it is unavailable, on the phone the wait for an act in flight, and once it is done the check that pops (`FaceKept`) before what stands, on the Mac before a decision's words and otherwise where the wait stood; a failure is said while the row still offers what was sent, or while the act is unresolved, every line sits inside the row's own insets; what was asked of a permission stands here until its reading arrives (`FacePageSession.asking`), and a control's refused value is named with its reason and one button that puts the saved value back |
| `FaceRowView+Plan.swift` | `FaceRowPlan`: what a `FaceRowView` draws and where, as plain values its parts take (the row, its look, width and fit, which slot its actions take, whether an act waits, its measured control width), equal when nothing drawn changed so a part is skipped; and the leaf parts that take only the words they draw: the title (`FaceRowTitle`), the detail on the title's line (`FaceRowDetail`), the two beside one another when they fit (`FaceRowBeside`) and the marks before the title (`FaceRowMarks`: a timeline dot, the disclosure chevron, level with the title and taking no more height than it, or its room in a section where another row unfolds, so every title starts at one edge, a wait, the glyph) |
| `FaceRowView+Trailing.swift` | A `FaceRowView`'s trailing side (`FaceRowTrailing`): its action slot beside a row with nothing else trailing, its actions beside its status while hovered, focused or waiting, or else its status with a wait and its Cancel before it, the status and its control drawn throughout, one structure either way so a control in it keeps its state when the wait comes and goes, the status's width measured in every look into the page's drawing whenever it holds the row's control (a field drawn apart is measured where it is drawn), so a control coming to the row is measured even at the status's old width; the status itself (`FaceRowStatus`: the inline group, a control, a meter and value, a time or the open chevron; in the house look a value that is done in the quiet ink), the inline group's cells (`FaceRowGroup`, each a `FaceRowView` cell, a column the row lacks held unseen), a cell (`FaceRowCell`, on the Mac its wait a small spinner beside its control that cancels it) and the control (`FaceRowControl`: a field, slider, stepper, date, switch or choice) |
| `FaceRowView.swift` | Native row drawing, inline controls and local action settlement, owned here and drawn by small parts that take values (`FaceRowPlan`, what the row draws and where) and the row's acts (`FaceRowAct`), so each part's type is short and a part whose inputs did not change is skipped, as is the whole row when its own values did not (`==`: its focus and folds are read from the session, each observed by itself); a status whose actions show on hover holds only its own width at rest, so the title takes the room there is, and the actions take their room while shown; `look`, whether the row wears the house look (`FaceRowView+Kit`), is the page's `facePageKit` unless `FaceFence.keepsMain` keeps the row, and the row hands it on to its controls; `moves`, whether the look may also rearrange it (its actions in the status slot, one lead and the rest quiet, a destructive action in More), holds unless the row is asking the user to decide now (its tone is attention and `FaceFence.staysPut` holds it), and a row held so shows its whole detail and every action in main's order and emphasis on a line of its own, none in a menu, and tells its controls (`faceStaysPut`); its trailing control's width is measured in every look into the page's drawing and read only where a row lays its detail or hover actions by it, so a change of look reads the width already measured and a house row is never redrawn by it; a row built takes the focus a keyboard move holds for it in the session, and lets go of its pending confirmation only when it leaves or its control does |
| `FaceSectionView.swift` | Shared face sections in native lists or door-supplied cards (a protected form whose host draws its actions draws bare, on the host's own ground), drawn from its `FaceDrawn` and skipped while that is the one it drew, a folded section's header the shared `FaceFoldRow`, a heading and footer stepped in by the door's heading inset and set apart from their content by its heading gap and, where the door sets one section gap, padded by its row insets when a section opens or closes on them; every title in a section where a row unfolds starting at one edge, and what a row unfolds standing under its title; its rows in a lazy stack where the scroll that holds the page reveals a row by its item (`faceScroll`), so a row off screen is neither built nor measured, each row and block built saying where it stands (`FaceMark`) and coming and going as `FacePassage` says; a canvas's asks tap through only at the Mac, an ask's failure in the door's outcome ink (`Inks.outcome`) in the house look and its bad ink elsewhere; a view, like a leaf, is drawn by the door that can draw it; on a page drawn in the house look a section `FaceFence.keepsMain` keeps is drawn as before, and otherwise a glyph every row of a named group shares, none of them carrying state, is left out (the heading already says it) and a list's headings and a flow sit on the heading inset (`look`), and only a section `FaceFence.staysPut` does not hold hands a flow of single-action rows to `FaceToolStrip` (`moves`); where a search follows its collection (`faceFollowsMore`) or the collection itself says it reads on (`more.follows`) the next part is read as the end comes into view, and a part that failed offers Try again |
| `FaceSlider.swift` | A bounded number drawn as a slider that holds the drag and settles once when it ends, on its step, or hands each new step to its row while dragging when the row takes it, and otherwise stands at the number it is given (`FacePageSession.drawn` keeps the user's own there); tick marks only for 10 steps or fewer |
| `FaceSourceStills.swift` | `FaceSourceStills`: the pictures a view or canvas image shows, loaded once per admitted source and version off the main actor, four at a time (a granted file read through its bookmark, an http(s) picture fetched with no cookies, cache or credentials, each stopped as it reads past 64 MB) and decoded by ImageIO as a thumbnail no longer than 2048 pixels (an animated picture keeps its bytes to play only within 16 MB, 600 frames and 2048 pixels, else its first frame), held while a view shows it, the newest 64 kept, an abandoned load cancelled, a failure kept as its words |
| `FaceStaleNote.swift` | The one word a composition says when a bound read has gone stale: "Stale, as of" its oldest last good answer as a short time, in the trouble ink inside the door's status well, and nothing while every source is fresh |
| `FaceStatView.swift` | A stat block: its label in the family's label (caption, medium, quiet) above one leading figure on the door's figure type (steady digits for a number, proportional for words; in its tone's status ink when it names one) and its unit beside it in the quiet ink, the signed change beneath (in the good ink when it moves the way `better` names, the bad ink the other way, else quiet), a trace under it of the stat's own trace once it holds three finite numbers (the numbers the agent gave or bound, or the past its bound value's read remembers; drawn only while the value is a number): a round-capped line on the family's data stroke in the lead ink (its tone's ink when it names one) over one fill of the area under the line only, a gradient of that ink from under a fifth of it at the line's highest point, easing, to nothing at the baseline (each point's height worked out once per trace, the area drawn as one path), scaled to the trace's own lowest and highest (each point placed after scaling by the trace's largest magnitude so huge numbers never overflow; a flat trace drawn level through the middle), its last point a dot in that ink inside a quiet ring, 36 points tall, and inside a levelled row of columns (`faceFillsRow`) growing to fill the height the row gives the card, so the card holds what it shows with no empty floor; a plain "No value" while nothing is there, the value rolling to a new number on the door's glide (still under Reduce Motion), dimmed when its source is stale unless contrast is raised, and one spoken line |
| `FaceStatusTableView.swift` | A status table block on one grid: its column headers in the family's label (caption, medium, quiet ink) on the rows' own columns when it has them, then rows of a label in the quiet ink, a magnitude bar in its own column between them when the values are numbers (the labels at their own width and the bar column taking the rest of the row, from 64 to 320 points, so label, bar and value read as one row and the bars as a chart; narrowing to 36 and then left out where the block is too narrow, so the bar yields before a label or value would be cut), and a value on the trailing column (a file path in either drawn as its name, the whole path its tooltip, long words cut in the middle; a name in a label's words under its dotted line, pointed at by itself); a numeric column in steady digits at one precision (the most decimals any cell has, at most one), each row's bar a 6-point round-capped run in the quiet ink exactly as long as its magnitude's share of the column's largest (at least one point when it is not zero, nothing for zero), growing from the column's leading edge when every value is 0 or more, from its trailing edge when every value is 0 or less, and when signs are mixed diverging from a zero rule at the column's middle (a negative running left, a positive right), none for zero; a calm row in neutral ink and a trouble or needsYou row's value in its status ink with the status's word before it in the same ink, said in words where there is no value, no chip or well behind it; the rows set from the block's top when a levelled row makes it taller, a plain "No rows" when empty, a value dimmed (a status ink to its own secondary level) when its row or the whole list is stale, unless contrast is raised, and one stale note for the table, each row known by its label (`LineKey`), so one that comes, goes or changes places moves itself, changes easing on the house glide (cross-fading under Reduce Motion), and the table spoken row by row |
| `FaceStyle.swift` | Door-supplied card and group surfaces, the look of a quiet action button (`lever`; the face's own filled button when nil), the folded-run gap, the one gap between a face's sections the door may set (`gap`, the space seen between them at every boundary, folded runs included: the stack and its columns take off what each section's edges carry in the insets, a section that opens on its heading or closes on its words padding them by the same insets, and a heading sits a small step over its content; unset, the window's section spacing and the folded-run gap), how far a section's heading steps in to meet its content where the card draws no plate, row density, insets, type (a composition's leading figure and caption among it, and the page title and the line under it a face draws itself, the system's large title and title 3 until the door names its own), the inks a drawing wears (`Inks`: calm, trouble and needsYou from the one table of materials unless the door names its own, a `bad` red at 4.5:1 or more on the light and dark card and the phone, the ink the house look says an act's outcome in (`outcome`: `bad` when its effects are known, else trouble), the track a switch shows when on (`on`, by default a green that keeps 3:1 or more against the system's white knob and against the light and dark row ground), `glass` the status inks pale enough to read 4.5:1 on clear glass's worst ground by `GlassLook`'s contrast model, its label plate the default glass look's shade (#121D22 at 94% in dark) unless the door builds it with its live look's own shade, the `lead` ink a lone series and a gauge's value draw in, the door's own `live` ink or none so live wears the foreground's full level, the near-opaque `plate` a label over marks sits on, and `series`, the public twelve-colour `palette` by default: blue, wheat, orchid, lilac, violet and rose, then each again at the other lightness, a dark and a light variant apiece, alternating light and deep so neighbours part in greyscale and for colour-blind readers, none on a status hue or the teal), the well that keeps status words legible, and the quiet ink a door may name for a drawing's secondary words (`faceSecondaryInk`, the HUD's glass ink there, so a chart's or canvas's captions never fall to a dimmer system level), and `facePageKit`, the house look, set by a page `FaceFence.keepsMain` does not keep and narrowed again by each section and row it keeps (those are drawn exactly as before, but that on a page, `facePage`, a row's detail stands beneath it and is read whole): on the Mac a row's name and status on one line with its detail full width beneath, a typed field on its own line, actions never over its words, switches, choices and fields in the house look, a status in one type with colour only for trouble, a glyph every row of a named group shares, carrying no state, left out, and the page's summary, headings and unplated rows on the heading inset; what may also be rearranged (the detail folded to two lines behind a chevron, actions in the status slot, one lead and the rest quiet, a destructive action or a flow's overflow in More) is only a row `FaceFence.staysPut` does not hold; `faceStaysPut`, set by such a row on its own controls, so a choice it sends at once keeps the system's segments; `facePageStage` and `chatStage`, the one `FaceStage` a kept page or a chat holds (`faceStage`, set once and never replaced, so showing or hiding it changes no environment value; elsewhere the standing one, always shown) saying whether the page or chat a view sits in is shown, or only folded out of sight with all it holds, or left, one inside another following it: self-running motion follows shown, while a reader, a presentation and what is typed end only when it is left, a face's confirmation out of sight with a fold and closed when the page is left, and a text input or shortcut under a left one disabled at the input (`faceInput`); and `faceAsksMarkWaiting`, set by a page whose face marks what waits on the user with an ask, so only an ask wears the door's answer ink there, every other page keeping the answer ink on an attention row's lead |
| `FaceTakeOut.swift` | A row taken out of the page it is on, to stand by itself: `FaceTakeOut`, what the window that can hold it does as a row is lifted, let go or taken out from its menu (`faceTakesOut`, absent where nothing can hold one); the row's address (`FaceRowAct.address`), the page, item or conversation it opens, else its own place on the page that draws it (`faceRowsPage`, none inside an opened item or past the first page of a list), and none for a row that answers an approval or for Trust; and the lift itself (`FaceRowLift`), one drag past `FaceTakeOut.slop`, lifted once and over however it ends, on a row with no control to drag instead |
| `FaceTimelineView.swift` | A timeline block: events in their given order, each known by its time and words (`LineKey`), on one grid: a mark for each on a rail in the family's rail ink drawn behind the rows between the marks (broken evenly, the same whole-point gap above and below each mark, and easing with the rows on the door's glide), each mark a ring in the full quiet ink (a calm ring for a good event, a heavier trouble ring for a warn one, a dot filled in the bad ink for a bad one), the newest event's mark filled (in its tone's ink, else the lead ink) inside a quiet halo whenever there are two or more events and every time is an instant, or every time a clock time such as 09:30 (read as `PartFace.Timeline` reads them; otherwise no event is named newest and the given order stands alone), then each time in caption type with steady digits in the quiet ink in the grid's time column (an ISO instant as a short time, seconds on every time when two neighbours fall in the same minute, the day added when it is not today, other words as written; a span's start and end joined by a dash) beside what happened in primary ink (a name in its words under its dotted line, pointed at by itself), under which a span (an event whose end is the same kind as its time and not before it, every span of the timeline's first span's kind) draws in its own row 3 points under its own words as a 4-point round-capped bar in its tone's ink, else the lead ink, on a hairline track every span of the timeline shares (one leading edge and one width: as wide as the widest spanned event's words, at least 96 points, but never wider than the words column, so equal spans draw equal and equal times line up) standing for the timeline's whole window (every start and end of that kind), at its place in that window, an event whose span cannot be drawn keeping its words and leaving the others' spans as they are; a plain "Nothing yet" when empty, one stale note, changes easing on the door's glide (still under Reduce Motion), and the events spoken in order with their ends, tones and the newest named; set from the block's top when a levelled row of columns makes the card taller |
| `FaceTone.swift` | `FaceTone`: the shared drawing's one palette read through the door's inks: a row tone's ink (quiet ones the secondary level, attention the trouble ink, done the calm ink, failed the `bad` ink, live the door's live ink or else the foreground's full level, lit rather than coloured, never the accent or the teal), the status colour a drawing token wears (`good`, `warn` and `bad` only, so `accent` and every other token draws in the primary ink), the series hues (the inks' series, the public palette by default, repeating past its twelve) and the sequential ramp a cell grid shades by (the first series hue stepped in lightness from near the door's label plate (the ground it reads on) to full, mixed in a perceptual space so neighbouring values part by lightness rather than by see-through) |
| `FaceToolStrip.swift` | A flow of single-action rows in a section the house look may rearrange (no row `FaceFence.staysPut` holds), on one line: the row whose action the face marks primary drawn as the chip and every other a quiet word, in the face's order as many as fit the width, the rest under a quiet More menu that stands where the first hidden row would, takes that row's keyboard place and moves on with the arrows as a row does, and holds each hidden row's link and action (unavailable or held ones disabled); a tool in flight always stays on the line with its wait and Cancel, and when a tool has an outcome, refusal or reason to show and not every tool fits, or the tools in flight do not fit, the flow wraps as it did before so nothing is hidden; the rows it hides are handed up (`FaceStripHidden`) so arrow keys skip them |
| `FaceView.swift` | Shared page renderer, adaptive sections, the face's columns and folded runs on the door's one section gap (across and down alike as seen), the session's one attention (`FaceAttention`: what is pointed at) handed to all it draws, with the ground whose click lets go, what it draws of what it is given the newest `FaceArrivals` let in, moved by the change it names, its sections as `FaceDrawing` drew them (levers first, a folded lever at the page's end) and one pass over what changed (`follow`: reads, keyboard order, the place held); given a `FacePageFrame` it is a page: its title, find field and the sections that say they are its tools (`tools`), wherever they stand, stay above its one scroll, the page is put back where the user was (`FaceRecord`: its place, and the keyboard on the row, control, button or Find that had it) and Escape in Find puts folds and place back; what its rows need of it handed down in one object kept for its life (`FaceHost`); columns measured once per width, a card in them starting at the width its column has so it is laid out once, and keyboard row navigation over the rows drawn (a tool strip's hidden rows skipped; where its scroll reveals a row by its item (`FaceScroll`), a move or a moved selection to a row not built yet asks it to reveal the row and holds the focus in the session until the row is built); the page's own title and line on the door's page type, a line with no title above it in the door's detail type; in a list it is the list's own rows, its title, filter and sections handed to the list with nothing around them (no scroll reader, no stack), so the list lays out and scrolls each row |
| `FaceWaitingLine.swift` | The one line a face shows while it waits on a read, a document or an act: a small spinner, the words in the door's detail type and the quiet ink, and a Cancel when the wait can be stopped (held while cancelling), its spinner still while its page is hidden (`facePageStage`), all on one line where they fit and otherwise the words wrapping with Cancel beneath them, its words never cut; on the Mac Cancel is the face's quiet button, on the phone the automatic button at least 44 points tall, fired by a tap on its List row unless the row keeps its own taps |
| `FaceWindowWatch.swift` | `FaceWindowWatch`: tells a face block whether its window is shown and uncovered, read when the block joins a window and each time the window's occlusion changes, never polled |
| `FaceWordTitle.swift` | Bounded one-line titles, whole titles at accessibility sizes, a title that holds the words Find is looking for drawn whole with them washed, and full accessibility labels |
| `FaceWords.swift` | A face's words (its title, line, footers and its rows' title, detail and value) drawn whole as text: what Find holds in them washed where it stands (a row's by the page's Find, the chat's by `findMarks`, the found place telling where it landed), and a run named by a link of the face's own (`[the spike](about:spike)`) under a quiet dotted line with a ground and a target of its own wherever its line breaks put it, both at once; never a web link; and `FaceLineView`, a face's line where a host draws it itself |
| `HUDChat.swift` | `HUDChat`: the three sizes the HUD's chat has, away in the card, small beside it, or full (`open` to the agent); `folded` is read as away |
| `HazeColor.swift` | Saved haze palette and shade projection |
| `HazeMood.swift` | Room haze opacity and speed by activity |
| `HazeView.swift` | `HazeView`: shared radial haze rig, overlap cap, weight and tempo; native geometry, lifecycle and phone tab clock |
| `LineKey.swift` | `LineKey`: what a line of a table or a timeline is known by, its own name and which of those with that name it is, so it keeps its place in the eye when others come or go around it |
| `NativeAgentMainButton.swift` | `NativeAgentMainButton`, the one main button of the Mac window and the phone: the text ink with the room's ink on it, giving under the press, a compact rounded control on the Mac and a full-height capsule on the phone; what answers something waiting on the user wears the teal answer fill instead (`FaceActionButtonStyle`) |
| `NativeAgentMaterial.swift` | `NativeAgentMaterial`: the one table of what the app is made of, named by meaning and read by the Mac window, the shared kit, the phone and their extensions: the room, the three inks (text, secondary, tertiary), what waits on the user (`needsYou`) and the button that answers it (`answer`, `onAnswer`), trouble, failure and calm, the washes a control wears and the type steps of a row (its corners are `NativeAgentRadius`, its main button `NativeAgentMainButton`); a device differs only where it is the reason (its own label colour, its text size); the glass of the HUD keeps its own inks (`FaceStyle.Inks.glass`) |
| `NativeAgentMotion.swift` | `NativeAgentMotion`: the one owner of how a change feels, for the Mac window, the shared faces and the phone. The table (`feel`): what happened to a thing (`Change`: arrived, moved, changed, asked, kept, refused, left) and whose doing it was (`Doer`) give its spring and its tick on the phone, and `show` makes a change with both, so a view says what happened and never picks an animation; the named durations, loop periods, curves and springs (the thinking glow, the mark as it hears, and every HUD pane, its arrival, fold and lift, read their own here), the transitions (what arrives lands on a soft spring, a small thing or a confirmation pops), the press every button gives by (`gives`); room in the transcript opens and closes on one frame-stepped ease (`eased`); under Reduce Motion every curve asked for through `respecting` is `StillFade`, which eases ink and opacity and puts every place, size and turn where it ends at once |
| `NativeAgentRadius.swift` | The one ladder of corners for the Mac, the shared kit and the phone: a control, what sits inline in a text or a row, a card and a plate |
| `NativeAgentSpacing.swift` | Shared spacing and page inset dimensions |
| `NativeAgentTick.swift` | `NativeAgentTick`: what the hand feels: on the phone for a change, named by the table in `NativeAgentMotion`: a light tick for an act given, a firm one when the Mac says it is done, a distinct one when it is refused and a soft one for a finished reply; silent while the phone hears the user (`isHushed`, set by the app), and on both an `edge` where a drag crosses something real, the only one the Mac's trackpad gives |
| `NativePanelPresentation.swift` | macOS shared-folder picker, bookmark grants and cancellable save and confirmation sheets |
| `PageRoom.swift` | A page's column stands in the middle of its page, whatever width a scroll bar takes from the scroll view: `pageRoom()` on the scroll view says how wide the page is, `inPageRoom()` lays a column out at that width from the page's leading edge, so a title, the rows that scroll under it and the bar at the foot share both edges, and nothing moves sideways when the bar comes or goes |
| `ProviderAuthModePicker.swift` | Canonical advertised authentication choices; a saved mode the account no longer offers selects nothing |
| `Reel.swift` | `Reel`: a film kept as a `.reel` Make piece, one more document of elements: places one behind the other, each with its words, its seconds and the piece that is its take, and sounds under them with the second they start at; what is wrong with one, which place a moment is in, and the changes a hand makes to one |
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
| `CountStatusValues.swift` | `CountStatusValues`: health, capture, download and notice facts drawn through the counts slot |
| `CountsFace.swift` | `CountsFace`: what waits on the user, the newest news on Today by its title and how many more (`newsLine`; `words`: the one sign of what they don't know yet), what is still out, panel freshness and status values for the Mac face |
| `DeskReply.swift` | `DeskReply`: the link a Desk item's Reply carries on the Mac, by the item's handle, and what taking it puts in the user's hand (`InHand`): the question that waits on the user there, by the waiting row's own identity and as it was asked, or the item by its title when it asks nothing and the Desk still offers it |
| `DisplayFrame.swift` | `DisplayFrame`: the Mac window's display rhythm (macOS only); the face feed applies what arrived once per frame |
| `FaceActLedger.swift` | What became of each act a window or phone pressed, by the id made at the press: still running, or its own outcome; an id it holds is handed back and never admitted twice; this process's record only, the oldest ended ones leave first |
| `FaceDeliveryReceipt.swift` | Event-settled pipeline delivery with cancellation and owner-close settlement |
| `FaceDoor.swift` | Drawn acts, held document and page reads (a coded refusal from either device's wire is a `PartCallError` again here, once) and navigation shared by native page doors, and the conversation an ask or Send through one speaks in, by its hand (`FaceHandPlace`) |
| `FaceFeed.swift` | `FeedValue`, what a feed carries, and `FaceValue`, one that may cross to the other process; publish finished slots together, tell a turn only to who shows its conversation (`show`, `leave`), report slots removed or omitted by a full replacement to `removed`, let go of a slot when the last view it belongs to releases it or nothing ever read it, stand on values a window kept until the body posts its own settled one, keep what the body last said when it has gone, less what was live (`disconnect`), replay to connection sinks and honor remote applied-frame barriers |
| `FacePageSession+Decisions.swift` | An approval answered once, held by its id wherever this process draws it (the Inbox, a chat card, Today, a sheet): `Call.decides` names the approval a call answers; from the press every row offering that answer says "Recording your decision…" and takes no second one, and only the approval's own record settles it (`FaceActOutcome.decision`): recorded, never offered again, whatever became of the work; decided otherwise (another device, another scope), closed with the record's own words for what was decided and where; still waiting, offered again; not known, held with Check on every row that offers it. A row whose reading no longer offers the answer says what the act still waits for |
| `FacePageSession+Standing.swift` | Which value a control draws, one rule for every control on every page, and whether the user is dragging one now (`dragging`): a plain one keeps the value the user gave it from the click until the page draws a reading as new as the one its act was answered from (`FaceActOutcome.revision`), and a refused one stays as a draft until the user puts the saved value back; one whose call `grants` (what the agent may do, see or keep) always draws the saved reading, with what was asked said beside it (`asking`) until that reading is drawn, and a text one that holds a draft names the saved text beside the draft (`unsaved`); a refusal belongs to the draft it refused, so putting the saved value back never takes a newer one; a field's and a form's accepted drafts give way at that same reading; and a `pane.set` slider's moves sent while dragging at the Mac: one in flight, the next only after it was accepted, and a refused step ends the steps but never the release, which sends the value the user let go of once the step is known, and nothing when that is the value that already stands, which only clears a refused draft; a drawing's mark goes the same way everywhere, its value kept until the release where a slider sends nothing live, and the value a write was answered with (`Answer`) kept for the hand that waits for it |
| `FacePageSession.swift` | Door-held edits, document demands and subject-owned operations above disposable rows (whether one is under way on a row, and what stopped it), each begun, done and refused through the motion table (`show`), a row whose act is under way or has just been done staying where it is (`staying`) until the check that says so has landed (`landed`), and what is held for a row following it to the group it moved to (`carry`), a decision always, as words, and any other act still under way or unsettled only where the same call is offered, else it stays with the row it was pressed on and what became of it is said by itself; on a conversation pane (its host hands the session the presentation it draws: version, publication, face), an act that hands the face's values onward (an ask, Send or Keep) first sets each edit still pending in the pane's own setters, found under the section identity the face draws them with (`FaceView.drawnID`) (text fields, folded or filtered or not, and pane forms, through the form's own validation), one at a time, each once the last one is drawn back, checking before each step that the same presentation still holds that control, and before them waits for every control's write still under way (a mark moved a moment ago), then acts; an ask or Send reserves what the conversation its door speaks in has in the user's hand at the press (`HandTake`), and the act's own settlement, a Check included, spends it or puts it back; any other setter's draft waits for the user's own submission, protected entry is never touched, and an edit not taken keeps every draft and sends nothing; what is held is told to the pane's body for the showing it was held on, and again when another is presented; and the page's drawing (`FaceDrawing`: its drawn sections and each control's measured width, observed per control so only a row that reads its control's width is redrawn by it), which `FacePageSessions` hands to every session it makes for that page and keeps for the dozen pages shown last, so what the page drew outlives an idle session's release, with the width its pages last measured (`FaceColumn`) shared by all of them; where the user was on the page (`FaceRecord`: the place, the item open beside its list, what is chosen, Find and the folds), which `FacePageSessions` keeps for every page it has made; the rows built now, the row a keyboard move waits on to take the focus when it is built, the row in focus (observed by item, so a move redraws the two rows it concerns) and the row last touched, on which a link that will not open is refused; and whether its lists are cut to eight rows (`cutsRows`: a conversation's, a card's and the phone's, never a Mac page's) |
| `FaceReadPage.swift` | Revision-bound document chunks for the signed phone read door |
| `FaceRecord.swift` | `FaceRecord`: where the user was on one page, kept by the sessions of the window for every page and item it has shown, however long ago (`FaceRecords`), so it outlives the page's session and its drawing: the row or block at the top and how far into it, or past its end (`FacePlace`), the item opened beside the list, the row last chosen, what last had the keyboard (a row, its control, one of its buttons, or Find), the filter, the folds opened (each observed by itself, the ones that change which rows are drawn also as a set), and the place Find started from |
| `InspectorFace.swift` | Inspector membership, redacted cards and pure shared collection/document projection |
| `MemoriesFaceTarget.swift` | `MemoriesFaceTarget`: the exact places a Memories row leads (graph, upkeep, a memory, a proposal waiting for the user, a rejected proposal) and the one link each of them has |
| `NativeCollectionPages.swift` | Shared graph collection and item projections from canonical device or body readings |
| `NativePersonInput.swift` | Shared user-input provenance for body input, renderer hand-back controls and what a press or key on screen may take in the user's hand |
| `OwnControls.swift` | `OwnControls`: each named control of the app's own while it is mounted, and where it shows on screen now when the agent rings it by name |
| `PageCatalogPublished.swift` | Notification announcing publication of the page catalog |
| `PageFacePublished.swift` | Notification carrying the published page identity |
| `PaletteRanking.swift` | How an open palette's candidates answer the words typed: their words made ready once, titles and Desk aliases before details, words in any order and Desk letters in order, with matching passages and a count before the display limit |
| `PanelFreshnessFace.swift` | Shared panel refresh receipts and selected panel reading state |
| `ProviderCatalogFaceValues.swift` | Shared provider catalog display values |
| `ProviderRoutingFaceValues.swift` | Checked routing and preference values shared by execution and faces |
| `ProviderSettingsFaceValues.swift` | Finished provider settings, conversation controls and catalog values for the face feed |
| `QuietToolPage.swift` | Shared page definitions and authored-page descriptions |
| `SearchWords.swift` | `SearchWords`: text made ready to be searched once, folded to one case, width and spelling, with ordered letters compared whole |
| `SessionListFace.swift` | Conversation column rows and reading state |
| `SessionNavigationFace.swift` | Session index readiness, navigation issues, recent arrivals and reading evidence by conversation and saved reply. |
| `SessionRowFace.swift` | Conversation list row title, preview and unread state |
| `SessionSearchFace.swift` | Conversation search results and reading state |
| `SettingsFace.swift` | Finished settings groups, preference scalars and permission-guide steps at the settings feed key |
| `SurfaceLayout.swift` | Saved layout vocabulary, seed and projection to surfaces |
| `SurfaceLayoutAvailability.swift` | Checked layout readback and shipped content names |
| `SurfaceLayoutFailure.swift` | Layout repair location, detail and action |
| `TurnFace.swift` | `TurnFace`, `TurnSessionsFace`, `TurnElsewhereLine`: turn values and quiet cross-conversation movement drawing |
| `WaitingFace.swift` | `WaitingFace`, `WaitingMatter`: what waits on the user, each matter once with its line, its whole words, the question with them as it was asked (`asked`), where it opens, the answers it has, whose words it carries and every record it stands for; an answer is drawn only beside the whole words, and the count is known only when every source was read |
| `WindowPicture+Page.swift` | A page as the window keeps it between two runs: its words and links at rest, without anything that asks for an answer, runs, counts or says how something stands; and `searchless`, the Memories page without the rows its own search field stands for, named by their ids, as the live page and its picture both draw it |
| `WindowPicture.swift` | `WindowPicture`: where the window keeps the last picture it held and the words the user has not sent, one file a conversation, a page or a place under the data root, and how the picture goes: a conversation's with it, or the whole of it when the agent's setup is reset, the user's words staying |
| `WorkPaneFace.swift` | Shared Work pages: Steps, Screen, what can be done with one Make version, and the Sense leaf |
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
| `MobileHelpers.swift` | Revisioned helper edits and reading copies, each contact's row and thread carrying its rising revision and each message its standing; explicit Fast intent |
| `MobileSnapshotStatus.swift` | `NAMobileSnapshotGroup`, `groups`: live phone snapshot input declarations |
| `MobileTelegramSnapshot.swift` | Credential-free Telegram settings, model and poll-loop readback |
| `MobileTrustAction.swift` | Trust preset identifiers, labels and Full Mac disclosure shared by the Mac composer and phone Trust page |
| `MobileVoicePreference.swift` | Read-only Mac voice preference carried by the core mobile snapshot |
| `MobileWorkActivity.swift` | Bounded mobile experience projection, activity DTOs and revisioned experience snapshot |
| `OrganismLivingStatus.swift` | `OrganismLivingStatusFile`: read-only body status; unavailable stays explicit |
| `PersonaDocument.swift` | Shared finished personality document used by the editor and agent pages, with who wrote or took out each of its passages and when |
| `PersonaModels.swift` | Shared persona values and name validation; PersonaEngine owns identity |
| `ProviderAuthStatus.swift` | `ProviderAuthStatus`: credential-proof display; providers own dispatch eligibility |
| `ProviderCatalogStatus.swift` | `NAProviderCatalogStatusCodec`: credential-free metadata over device status |
| `ProviderCatalogWireModels.swift` | Shared provider/model values and group vocabulary; callers own reasoning policy |
| `ProviderInfo+ShownName.swift` | `ProviderInfo.shownName`: the name the user reads for an account on the Providers page and its sheet (Claude account, ChatGPT account, Anthropic API, OpenAI API, xAI Grok, Google Gemini, DeepSeek, else the runtime's `display_name`); routing, sorting, Telegram, the phone snapshot and the agent's account list keep `display_name` |
| `RuntimeHealth.swift` | RuntimeHealth: Doctor verdict, independent runtime reachability and report availability |
| `TrustPolicy.swift` | Shared checked policy presentation and its typed surface values |
| `PartFace+About.swift` | What a thing on a face is about: the short name (`about`) a mark, row, block, chart series or data point, table row, timeline event or link in its words carries, everything sharing one standing out together when the user points at any of them; a face's words with such a link (`[the spike](about:spike)`) made plain at admission, each named run kept beside them (`Named`), so no reader downstream meets a link; every name a face draws and how often, the documents whose names are known only once they are read (`unread`); and the rows its marks alone show, a hidden row's own children standing in its place |
| `PartFace+Ask.swift` | `PartFace.Ask`: a thing on a face (a row's button, a canvas item) whose tap is the user's word to the agent, its bound `page.ask` call, its hold while the agent answers, its button, and where a face's asks are found |
| `PartFace+Binding.swift` | Binding by name: a composition field's path into its view's reads (`reads.<name>.<key>…`, one `[]` taking each element of a list) bounded before it is split and refused with its shape (a refusal never echoes the path; a miss echoes it clipped to 60 UTF-8 bytes), resolved to the value there or to why it is not there, a list's fields all taken from one list (its first rows only, each element's missing key or wrong kind named with its row), each bound field marked stale with the last time its read confirmed its answer, and a bound field that does not resolve left empty, never guessed |
| `PartFace+Canvas.swift` | A canvas block's logical space and the items drawn on it in order (rect, ellipse, line, path of lines and curves, arc, text, symbol, image, group), its colours (the surface's levels, the status words, the drawn family's named inks grid, rule, track, calm, attention and series1 to series12, or hex), limits, its stretch line (given more room than its width, each top-level item's x at or right of it moves with the trailing edge, so a box that crosses it widens), its flow (a text with lines above 1 broken into the lines it takes at any depth, every top-level item below a top-level one moving down by the lines it added and the canvas growing by them) and its reading: one entry per item, a group's words within its entry, then each paragraph's text in full |
| `PartFace+CanvasCraft.swift` | A canvas item's craft: a paint that is a colour or a linear, radial or angular gradient, its glow, shadow, clip (which may fade) and motion (a named one or a drift between its drawn state and another), the fields each kind takes, and the flat order its reading follows, an asking item read as one that asks |
| `PartFace+Chart.swift` | A chart block's mark (line, bar, area, point, a sector's parts of a whole or a cell grid's rows), axis labels, series of points (given, or bound to one list of its reads, x counting the elements only when it is not bound, a bound point whose x misses or is not the chart's one axis kind (the given points' kind, else its references' x kind) left out and named with its row; its x numeric when every point's x is a number, or with no points every reference's x), how several bar or area series stack, its grid, legend and tick hints, its reference lines (a numeric line may hold a slider by row id) and bands, the stale freshness its binds took, and its reading as a compact table, a sector's parts with their shares and total, with each reference named and its staleness said; what newer renderers draw and older ones ignore as unknown keys: a point's uncertainty band (`[x, y, low, high]`, both or neither, low at most high, bindable as low and high, a bound row whose low lies above its high drawing no band there and named among the misses, one whose low or high misses (named by the bind) none either), a series' palette ink (1 to 12), the one highlighted series, a link name shared by charts whose pointed x moves together, small multiples (line and point charts only, since an older renderer stacks bar and area series it would draw together), a callout at a point (`at`) and a shaded x range (`span`) among its references |
| `PartFace+Composition.swift` | Compositions as one family: the block kinds that are finished parts the agent fills with data (stat, gauge, status table, timeline), a face's binds (theirs, a chart series' and a view's src) resolved against its reads with what did not resolve kept on its block, a stat with no trace of its own tracing its drawn values from the face last drawn, the reads its binds name, a composition's reading (with those binds named, the first six and how many more), and the number and change words they share |
| `PartFace+Gauge.swift` | A gauge composition: a bounded value with its label, unit and range (its min 0 only when neither given nor bound, so a min that does not resolve leaves no range), its share of the range held to 0 through 1 and said plainly when the value falls outside it, its figures whole except one decimal under 10 when it carries one ("58%"), that one rounded figure also giving its share (found after scaling the range by its largest magnitude, so a range whose width overflows still places it), its optional warn and critical lines (lower is worse with low_is_bad; one outside a range its bound ends give is ignored and named among the binds that missed) and the level its exact value has passed (against the exact lines, so the state never comes from the rounding), the state word a gauge with a line or named zones says (its zone's given name, else Normal, Warning or Critical), its optional target within its range (a bound one outside it ignored and named), said exactly as given, its form (dial, ring or bar; an older renderer ignores it with zones and target and draws its dial), the fields it binds (value, min, max, target) and which are stale, and its reading |
| `PartFace+Handle.swift` | `PartFace.Handle`: a canvas mark or chart rule that moves a number control of its own face along a line or a turn; the control it holds once bound (`Grip`: its row, bounds, value and setting call, the very ones its slider has), where a value puts the mark from where it was drawn (a mark its face did not redraw stands `drawn` at the value it had), the value a move of the hand gives, landed on the control's own steps; only a control found once, that can move, asks nothing first and is set by the pane's own setter (`Call.sets(row:)`) is bound; and what is left of it in a still, the mark where it stood (`settled`) |
| `PartFace+Line.swift` | The figure a face with no line of its own rests as: its first stat or gauge, with its label and unit |
| `PartFace+Named.swift` | A run of a face's words with a name of its own, where it stands in the plain words (`Named`): read once out of the link that named it (`[the spike](about:spike)`), found again in a text's range, and carried along when those words are drawn on one line, broken into lines or cut; and the names a markdown document's own links give |
| `PartFace+Needs.swift` | A standing page's own line: the rows that need the user, found where they stand and named one or two at a time (one that only marks a standing fact and has nothing to press is not named; a section of one thing's values is named once, by its title), or its quiet words when none does; and where a line names such a row, for the door that makes the name a way there |
| `PartFace+ScanCode.swift` | A link as a code a camera reads, drawn as a canvas: black runs on a white plate with its quiet edge, whatever the surface's light |
| `PartFace+Stat.swift` | A stat composition: one number or short value with its label, unit and optional signed change (a data size read in its largest sensible unit to three significant figures, its change kept in the unit and precision it was given), its tone (good, warn or bad, for the figure) and which way its change is better (up or down, judging the change good or bad), both ignored by an older renderer, its trace (given, bound to a list, or a bound value's own read's past), the fields it binds (value, delta, trace) and which of them are stale, and its reading |
| `PartFace+StatusTable.swift` | A status table composition: optional column headers, rows of a label, a value and an optional status (a file path kept whole to 1024 characters, bound or given) (calm, trouble, or needsYou only while the row waits on the user), each row binding its own fields or the table taking its rows from one list in its reads (every field from that list, an element's missing key or wrong kind named with its row, a status that is not one of the three reported as a row's own is), which fields are stale, and its reading |
| `PartFace+Still.swift` | A face at rest, `stilled`, built by naming what it carries: its words, numbers, charts, compositions and canvas as they were drawn, its links, a control or form field as its value in words (never a secret field's, nor a protected form's), a chart line at its value without its grip (a secret-bound line omitted), a mark in a handle where its control put it and the handle gone (a secret-named one where it was drawn), a leaf as the words that say what it shows, every name kept, and a source as where it comes from and the version drawn; so no call, read, argument, ask, bind, motion, address or file grant is on it; `resting`, one whose pictures stay open, for a face still on screen; and `sourced`, a saved still with each source's facts made again from its own origin alone |
| `PartFace+Tabled.swift` | A drawn face read as rows, in the order it draws them (`tabled`): everything it names with what it says beside it, whichever part of the face says it, each chart's points rows of its own with a column for each series, a control or a series that only says amounts already named adding none, and the sections named when more than one holds rows |
| `PartFace+Text.swift` | Page prose, committed form values and Table boundary readings |
| `PartFace+Timeline.swift` | A timeline composition: events in the order given, each a time (an ISO 8601 instant drawn as a short time, or the agent's own words) and what happened, with an optional end that makes it a span (the same kind as its time, both ISO 8601 instants or both clock times such as 09:30, never before it, every span in one timeline of one kind; a bound end that breaks this dropped from its own event alone and named among the misses) and a tone (good, warn or bad), both ignored by an older renderer, the clock-time and instant reading the view shares, given or taken from one list in the view's reads (an element's missing key or wrong kind named with its row), which fields are stale, and its reading |
| `PartFace+View.swift` | A view: one source of pixels the agent names with `src` (a file on this Mac, an http(s) address, a Make piece, or the path or address a read gives through bind), drawn at its section's full width or as a canvas image; its grammar, its medium decided by what it names (a picture, a movie, a document Quick Look shows, a live page, a piece; an address with no telling extension is a page, a picture where a picture is asked for), its frame from aspect or height before any pixel arrives, what the core admitted for each source or why not, the live budget a pane and all panes keep, and its reading |
| `PartFace.swift` | Shared page values, documents, typed forms, charts, canvases, compositions, views, columns and installed-phone notes; feed keys and catalog, the tone a face's line carries; a pane's snapshot naming the host it stands in while it is out of its conversation and the line it rests as; a call's `plain`, the body's mark that its catalog finds no authority in it, which call equality ignores; a row's control, read and ask and a section's block are each kept once and shared (`SharedValue`); the face a snapshot draws, its keyed levers riding the rows they name, worked out once (`FaceOnce`) |
| `PartFaceSnapshot+Text.swift` | Snapshot prose and native levers for the agent door and Telegram, in the order the page draws them: levers first, a folded lever last |
| `Base64URL.swift` | `Data.base64URLEncodedString`: unpadded base64url (RFC 4648 §5) for tokens and credentials |
| `ContinuationOnce.swift` | `ContinuationOnce`: first outcome wins; typed Stop/deadline waits preserve writes |
| `JSONByteScanner.swift` | JSON byte spans; callers own validation and duplicate keys |
| `LatestRead.swift` | `LatestRead`: owner-isolated reads return their result; publication advances only |
| `MacClipboard.swift` | Checked main-actor replacement of the Mac pasteboard with plain text, or a table as tab-separated text and HTML |
| `MemoryPressureSense.swift` | The one memory-pressure source a process has: its level now, and each level as it comes, for whatever holds memory it can give back |
| `ModuleLog.swift` | Module diagnostic formatting and credential scrubbing |
| `NativeTimestampFormat.swift` | Per-thread wire timestamp formats; the ISO instants the app and its services write are read digit by digit to the millisecond, and any other form by Foundation; explicit precision, UTC suffixes and calendar-day zones |
| `NotificationCenter+Synchronous.swift` | Synchronous delivery of typed messages on the posting thread or requested queue |
| `OperationWaitBudget.swift` | Wait ceiling while the producer retains settlement |
| `PictureLimit.swift` | `PictureLimit`: the largest picture a model takes in without shrinking it first, by its longest side and its patches (Claude before 4.7 and GPT before 5.5 take smaller ones), the size a picture is drawn to fit it and the tokens that size costs; none is sent larger, so a point the model names is a point in the picture it was sent |
| `ProductLinks.swift` | Where each half of the app is had: the iPhone app's App Store page and the Mac app's download |
| `SHA256Hex.swift` | `SHA256Hex`: lowercase hexadecimal SHA-256 of bytes or UTF-8 text, and of any bytes already in hand, such as a digest or its prefix |
| `ScopedWaiter.swift` | `ScopedWaiter`: one-shot parking; cancellation and deadlines release only their parker |
| `SecretPatterns.swift` | `SecretPatterns`: credential patterns, each with the literal signs no match can be without; one pass over a text's bytes finds every sign it holds, and only the patterns whose signs are all there are run. |
| `SentenceEnd.swift` | Sentence endings for joined lines and previews, including stops inside quotes or brackets and sentences written without spaces |
| `SharedValue.swift` | `SharedValue`: a large value kept once and shared, so handing on what holds it hands on one reference; it is saved, sent and compared as the value itself |
| `StableHash.swift` | SHA-256 identity UUIDs over exact UTF-8, full hex over sorted JSONEncoder output, and FNV-1a-64 |
| `StoreReloadDebouncer.swift` | `StoreReloadDebouncer`, `Timer`: the first signal sets the reload, later ones ride along, and one is in flight until actual exit |
| `TextBoundary.swift` | How to split search terms, where to shorten a line at a word and whether adjacent writing needs a space, using the system word breaker and Unicode line break classes |
| `TextClipping.swift` | Character prefixes with required nonnegative limits or negative limits meaning unlimited |
| `TextNormalization.swift` | Trimmed lowercase, collapsed whitespace and lowercase word keys shared across surfaces |
| `TextPassages.swift` | A text cut at its blank lines into passages that join back to it exactly, each also as its exact words and the line ends after them, and the name one passage's words go by |
| `TrimmedText.swift` | `trimmedNonEmpty` on `String` and `String?`: whitespace and newlines trimmed, nil when nothing is left |
| `TurnSecretRedactor.swift` | `TurnSecretRedactor`: shared credential recognition; callers own size bounds. `TextMemo` holds what a text came to, in two halves: a full half becomes the past one and what is asked for again moves out of it, so a long reading never drops what every turn asks |
| `UserLocale.swift` | The user's preferred language with the device's region and clock |
| `UserWaiting.swift` | `UserWaiting`: the one owner of whether a user is waiting on a turn; `Serving` and `LongWork` name whom long work serves, and upkeep gives way until nobody waits or the user needs that same work |
| `VolumeIO.swift` | Serial off-pool filesystem work, with whole-archive hashing and the listing of copies each on its own lane; issued writes own physical completion |
| `WholeWords.swift` | Where a text says a name whole: any case, never inside a longer word |
| `OfflinePage.swift` | `OfflinePage`: the one rule every made page is drawn by, on the Mac and the phone: its own scripts off, a store of its own that keeps nothing, everything but the file, its folder and what is written in it blocked before it is loaded, and a page whose rule can't be set never loaded |
| `PagePrint.swift` | `PagePrint`: a made page written as a PDF on this region's paper, by the shelf's own rule (no scripts, no network), broken into pages the way the page itself asks, with its colours, nothing shown and no printer used |
| `PageSight.swift` | `PageSight`: a page drawn with nobody looking, by the shelf's own rule (no scripts, no network), in a window that is never shown, one page at a time: its screens one below the other, a part of one drawn at its own full size, and the whole printed to a PDF |
| `PaperSize.swift` | `PaperSize`: the paper people print on where this Mac is, US Letter or A4, in points |
| `ReelCompositor.swift` | `ReelCompositor`: one frame of a playing film: the take's own frame as it is where it fits, turned and set whole over black where it does not, or the still or word card its place stands on; `ReelInstruction` says which for one stretch of the film, and `ReelGround` is the one second of dark that lies under places with no film |
| `ReelFilm.swift` | `ReelFilm`: a reel as one film AVFoundation plays without a render: its takes put behind each other in a composition that holds only where each file is and which seconds of it, one instruction for a place, sounds laid under them at their levels, how long each is heard, and a word for each take that is missing or can't be read; the same film gives its frames and writes itself out |
| `ReelSheets.swift` | `ReelSheets`: the still pictures and word cards of a playing film, each drawn at the film's own size when its place comes near and at most three held, so a longer film holds no more |
| `Sight+Raster.swift` | Verified picture bytes or a file, upright at the selected page or the GIF frame visible at the requested second |
| `Sight+Sheet.swift` | One sheet for pictures, pages and samples, with space under each cell for its own key even when the picture is missing |
| `Sight.swift` | `Sight`: a file looked at, one way for all of them: a movie at its seconds, a film of places at each place with its words, a document at its pages, a page at its screens, a 3D model from its sides, a sound by its wave and a picture at its frames or pages; one sheet of named samples at the times actually decoded, with a moment that one by itself, and a part of either drawn from the file at its own full size; a PDF from the bytes already read too, without the pages withheld; a held area and its whole from one frame; what a file measures, and its first picture |
| `SolidInPlace.swift` | `SolidInPlace`: a 3D object standing in a conversation or in the open piece, turned by a drag and tilted a little, a press on it told to its place, a drag up or down the phone left to the conversation; drawn only when it changes, its own movement held still when the reader asks for calm, and why when it can't be read |
| `SolidScene.swift` | `SolidScene`: a 3D file stood on a table that turns, whole in sight from a little above, its own lights and cameras left out and lit evenly, the same for the agent's four sides, the chat and the phone |
| `SoundWave.swift` | `SoundWave`: a recording or a stretch of it read once for its peak and its wave: how loud each twentieth of a second is, where it is silent and where it is clipped, on the recording’s clock |
| `ThingAlive.swift` | `ThingAlive`: what lies over the first picture of a thing in the conversation while somebody can see it, on the Mac and the phone: a movie playing muted and round again, heard when its one button is pressed, a 3D object turned by a drag (`SolidInPlace`), a sound played by a press with a line where it stands on its wave; nothing of it exists out of sight, a movie goes on from where it stood when it is seen again, muted; a file not here yet is asked for as it is seen, and again as it is pressed, and under Reduce Motion or Low Power Mode it stands on its first picture until it is pressed |
| `ThingShape.swift` | `ThingShape`: what a file is to somebody looking at it (a picture, a movie, a document, a page, a 3D model, a sound by its wave), its own shape and a movie's or a sound's length, measured once, so its place is known before it is drawn, apart from the version on the attachment; a file nobody can look at has none, and a sound goes to the phone without a shape |
| `MicrophoneConverter.swift` | `MicrophoneConverter`: microphone audio in one fixed format, whichever device it comes from |
| `PhraseSpeaker.swift` | What says one phrase at a time for `TalkPlayback`, silent at once when told, and what it reports of the phrase it is saying |
| `SpeechListener+Files.swift` | The same recognizer on a recorded file: a voice note, an audio file or the sound of a video, whole, with its doubts |
| `SpeechListener.swift` | The one on-device recognizer, for every microphone and file on iPhone and Mac: Apple's transcriber for the user's language and its installation, audio ranges, revised and final phrases, and where speech starts and stops |
| `SpeechPassage.swift` | What recognition heard, kept by audio range: revisable and final phrases, withdrawn words and words already taken |
| `SpeechUtterance.swift` | `SpeechUtterance`: original recognition evidence with doubts confined to untouched speech |
| `SpokenExchange.swift` | One device's clock from the last timed word through playback start, keeping only measured intervals for the receipt |
| `SystemPhraseSpeaker.swift` | Apple's voice saying one phrase, on iPhone and Mac, in the voice chosen for that phrase's words or not at all with the reason; a phrase that was silenced never speaks for the next |
| `TalkPlayback.swift` | Answers spoken as they grow, one phrase at a time, on iPhone and Mac: silenced at a sound, resumed at the interrupted phrase, retired by words, and where an answer was cut short said once with the last phrase heard whole (`HeardTo`) |
| `VoiceSound.swift` | What the microphone heard in one press, handed to recognition in the order it came, on iPhone and Mac: up to two minutes wait for a recognizer still getting ready, and past that the press is told |
| `ChatContentBlock.swift` | Literal code fences and rendered prose blocks |
| `ChatContentCache.swift` | Process-local bounded FIFO storage for parsed chat |
| `ChatLinkPolicy.swift` | Allowed link schemes, stripping untrusted links, and where a link goes in a few letters when its own words do not say it, read from the parsed address: the host first and never cut from its end, http named, no user name or password, the path cut when it is long |
| `ChatMarkdownTable+Copy.swift` | A table's rows as tab-separated text and as HTML, for another app to paste |
| `ChatMarkdownTable+Hand.swift` | A table's row and its selected chart cell as the thing the user holds, and that row found again in the table by its cells, never by its number alone |
| `ChatMarkdownTable.swift` | `ChatMarkdownTableParser`: pure prose segmentation and alignment/cell parsing of transcript tables |
| `ChatRichContentParser.swift` | Checked fenced-code and inline Markdown grammar |
| `ChatStreamPacer.swift` | How much of a growing answer stands: at the Mac's word rate, or, where words come some at a time (`TranscriptArrival`), what has come spread evenly until the next is due |
| `ChatTableOrder.swift` | A transcript table's columns, each read once as what it holds (`TableColumn`), and the row order a click on a header gives, a row still being written staying last |
| `FindMarks.swift` | `FindMarks`: where the words being found stand in one hosted view and which of those places is the current one, looked up by the piece a view draws (a row's own through `on`) and handed down its environment so the view that draws the words grounds each match: soft, or firm for the current; the piece that holds the current one tells whoever holds the view where it stands (`landsFound`, `FindLanded`) |
| `FindWords.swift` | `FindWords`: words the user looks for and the one spelling a conversation, the palette and the sidebar are matched in: case, character width and optional marks ignored, decimal digits alike across scripts, straight and curly quotes alike, a line break or a hard space the same as a space, each match kept at its place in the text as written |
| `HeldRow.swift` | `HeldRow`: one row of a conversation with everything drawn for it, its face and its resolved things, and a digest that is the same in every process for the same row |
| `HeldStretch.swift` | `HeldStretch`: rows of a conversation that stand together, and how many are missing before them; and the joints between several of them as the press is told them |
| `OpenWords.swift` | `OpenWords`: words of a reply that stand for something still open, marked in the paragraph that says them, once, by the letters and the signs that change what they say, never on a link, which keeps its own address, with the thing they stand for beneath them until it is pressed |
| `ReplyReading.swift` | Where the user reached in one conversation, by saved answer, joined to the rows in their own order from a bookmark or the first recorded reply. A live or missing row ends the stretch. |
| `SheetTable.swift` | A table kept as a CSV or TSV file, read and written by the standard quoting rules |
| `StreamingParagraphText.swift` | Visible streaming paragraph words and incomplete markup edges |
| `TableAmount.swift` | A table column of numbers read whole: which mark groups and which is the decimal, and one unit, the device's grouping mark resolving a tie, a doubtful scale giving only an order when both readings agree on it, each decided once from every cell and from the unit its header writes, a unit's case kept (a metre is never a million, a bit never a byte), the axis taking its words from the one greatest cell; numbers that only give an order (a place, what the header calls an identifier, a version or a phone, and any whose unit is in doubt, a bare one beside others with a unit too) are ordinals, and bare whole numbers from 1900 to 2100 are years |
| `TableChart.swift` | A transcript table seen as a chart, or nil when it would make a poor one: decided once from the finished table's read columns. The first column of words or dates names the rows; a row whose name says it is a total or an average is left out when its amounts prove it, or when it says nothing else; moments make a line, a few short names standing bars, other names lying ones; amounts of one unit are series together at the size the greatest was written in, bare numbers only within tenfold of each other, and different units are measures apart; only a column read as amounts is drawn, and not one that never differs; a series is known by its column, and no two are shown by one name; names that repeat, more bars than can be told apart and too many series make none |
| `TableChartLayout.swift` | Where a table's lying bars stand: names down one side, no wider than their words, their share or what the bars leave them, then a column for each measure on its own scale, every bar run from that column's zero with room kept for the words at its end, and a row as tall as its name or its bars; it is never narrower than the least at which the words and a readable bar fit, which is what it asks for when no width is given |
| `TableChartRows.swift` | A table's names as lying bars: a row for each, every amount's own words at its bar's end and a blank left as its words with no bar, measures side by side where they fit and one under another where they do not, one too wide for its place scrolling sideways as a wide table does; each amount has its own target (`FaceNamedTarget`) with the printed cell, and the row name says where it is drawn when it is gone to |
| `TableChartView.swift` | `TableChartView`: a transcript table seen as its chart (`TableChart`), the same for every door: moments and a few short names on the chart family's own axes (`FaceChartView`) in the cells' own words, one chart a measure sharing the pointer, other names as lying bars (`TableChartRows`), in the order the table stands in; a name is a row, so pointing says it, holding a point asks about its cell, a right-click's menu is that row's, and a row gone to is pointed at where it is drawn |
| `TableClock.swift` | A table column's clock times: hours with AM or PM before or after them, or hours and minutes, as seconds into the day |
| `TableColumn.swift` | What a transcript table's column holds, read once and kept apart: words, amounts whose marks read two ways, amounts with the unit they were written in, moments (years, dates or clock times, with how long until they come round again when they name no year or day) or ordinals, numbers that only give an order; and a unit (`TableUnit`): the words written before and after an amount, how much one of it is, and which other units it can share a scale with |
| `TableDates.swift` | A table column's dates, read when one form fits the whole column, the user's own order of day and month deciding only where both fit, with the length of the year they come round in when that form names none |
| `TableLook.swift` | How the user left one transcript table: seen as itself or as its chart, and the order its rows stand in; `TableLooks`, one look for each table by its block, shared by every window that shows it and kept until the app quits |
| `TalkSitting.swift` | `TalkSitting`: one sitting of a conversation seen from above: the message it opens at and where that stands in the whole of it, when it began, the words it is known by and whether the user said them, and the pictures made in it, a few of them and how many more |
| `TranscriptArrival.swift` | How an answer's words come to a reader that gets them some at a time: how long until the next are due, and the frames a second they are laid at; the things placed among them wait for the words before them |
| `TranscriptAttachmentHosts.swift` | `TranscriptAttachmentHosts`, `TranscriptAttachmentFrame`: one retained hosted view per attachment block, measured at the column width (a drag of the window's edge keeps each last measured height and measures once when it ends), placed over its paragraph while it is on screen, its box told as it comes into and goes out of sight (`sighted`), a change of height while in sight eased where its box asks for it or its reader turned it here (`turning`, over once its own new height stands), (`grow`, stepped by the reader that owns the motion, the view cut at the room it has so far, and at its full height at once when it goes out of sight), and out of the window's tree once the document lets its paragraph go, a block of a known height hosted only when it is first on screen, and the self-measuring root it draws in |
| `TranscriptAttachmentPreview.swift` | Embedded PNG preview for a transcript attachment |
| `TranscriptAttributes.swift` | Transcript attributes preserved by the press and TextKit's native bridge |
| `TranscriptBlock+MessageActions.swift` | Structural admission for transcript message actions |
| `TranscriptBuild.swift` | Content-keyed conversation blocks for the press and phone, a shown view standing under the row that holds it (the run of tool rows that showed it, or a contact's message), the last showing of a pane there only, where a spoken answer was cut short, the time above what is drawn after an hour of nothing drawn, the first block after each place where rows are missing, the things the agent showed standing at their place between the reply's paragraphs, the settings a run changed as one block where the door draws their rows (`settingRows`, the Mac), and the blocks of a message the window drew before the body saved it |
| `TranscriptChange.swift` | `TranscriptChange`: one thing a step left changed, as itself: what it is about, its name and place, what became of it, whether it was left undone, the receipt its undo goes by, whether that can still be taken back, and for a setting which one it is and what it was; the newest change of a turn stands for each thing, and the newest failure beside it |
| `TranscriptConversationExtent.swift` | The one mapping between the scroller and the conversation: the document's own height, the heights measured before paragraphs left it, estimated lines for the rest and for the rows missing at each joint; a change is summed again from its first paragraph only |
| `TranscriptDocument+Spoken.swift` | A message as the words a voice says: the transcript's own pieces without their marks, a table read row by row, a bare link by its site, code left on the page, and a place in the phrases checked against the words already read |
| `TranscriptDocument.swift` | The conversation as one document on Mac and iPhone: blocks (the line of what the user held as they sent among them, over their words), attachment references (a shown view's and the settings a turn changed among them), the block ids both sides derive |
| `TranscriptFindText.swift` | `TranscriptFindText`: the words of one transcript block that can be found, decided once for the body that searches and the window that marks from what its place draws: running text and code as one piece, and a table's cells, a card's or shown view's title, line and rows (each under its row's item), a step's file names and the names of the settings it changed as pieces of their own, every match in each with its offset; a view taken out has only its title, what could not be opened has the line that says so, and what is only counted, waited for, pictured or quoted from elsewhere over a message has none |
| `TranscriptJoint.swift` | `TranscriptJoint`: a place in a shown conversation where rows are not here yet: the rows on either side of it, where the first missing one stands in the whole of it, how many are missing, and the day the words below it were said |
| `TranscriptLayout.swift` | `TranscriptParagraph`, `TranscriptFragment`, `TranscriptFoldFragment`, `TranscriptLayoutDelegate`, `TranscriptAttachment`, `TranscriptShapes`: paragraph kinds and gaps, fragment and bubble geometry, inline code's ground, the fold chevron in its headline's ink, fold hiding, an attachment with nothing left hidden with its gap, attachment room and decoration shapes for Mac and phone |
| `TranscriptLiveMarkdown.swift` | Incremental complete markdown blocks, one reparsed open tail and source-to-glyph reveal cuts, with where each placed thing stands among them |
| `TranscriptMarkdown.swift` | A message's markdown as document pieces (paragraphs, lists, headings, quotes, code, tables), stamped as blocks |
| `TranscriptMeasuredSums.swift` | Running sums of the paragraph heights measured so far and the lines they stand for: a height learned, a paragraph added and a sum read each cost the logarithm of the conversation, never its length |
| `TranscriptParagraphEdit.swift` | `TranscriptParagraphEdit`: one run of paragraphs replaced by another, the edits that turn one page into the next, and whether edits fit the page they are for |
| `TranscriptPictureGrid.swift` | Pictures at one point in a message, in reading order at the width of the conversation, with their places held while the originals arrive |
| `TranscriptPlace.swift` | `TranscriptPlace`: where a shown thing stands in a reply's words, counted in the letters and digits of the words as shown so marks and spacing never move it: after the paragraph that holds the last word said before it, between the drawn pieces or between the paragraphs of the raw text a messaging door or an export carries |
| `TranscriptPress.swift` | Actor-owned transcript blocks, rendered paragraphs, none of which leave the process that draws them, and what is next for each reader after the version it shows (`next`), which it asks for once that one stands: its opening page alone first, a bigger step for a slow one, and after a step that could not be laid nothing until the page changes |
| `TranscriptQuietLine.swift` | A quiet line that stands under a row or over the first one, and the detail it opens to or the place its press goes to |
| `TranscriptReaderCore+Answer.swift` | An answer holds still for its reader: a new answer is followed as it grows until its first line reaches the top, where following stops and the rest goes on below; when all of it fits again, as when its window grew or a picture in it was taken out, following goes on; the reader's own move to the end follows that answer to its end |
| `TranscriptReaderCore+Copy.swift` | Visible selection, its block endpoints and Markdown copy projection, without the line of what the user held over a message |
| `TranscriptReaderCore+Extent.swift` | The reader's place in the whole conversation and the way back from a place asked for: what the scroller shows, the paragraph its thumb was put on, the day it is in, heights kept as paragraphs leave the document |
| `TranscriptReaderCore+Growth.swift` | A shown view, or a table turned to its other look, changing height in the document: its room opens or closes on the door's own ease (`growthEased`), one step per display frame, each step holding the reader's place (`keepingPlace`); at once under Reduce Motion or while its window is not drawn |
| `TranscriptReaderCore+Ink.swift` | The growing edge on Mac and phone, paced in sight or while followed. A continuing paragraph takes its new source and ink together. Packets and frames splice from the first changed character or attribute, leaving the visible prefix in place. |
| `TranscriptReaderCore+Quotes.swift` | One count and copy button above each quoted passage in the viewport, outside the selectable words, taking only the finished block shown at that press |
| `TranscriptReaderCore+Sent.swift` | The user's messages this window sent, each drawn after everything that stood in the conversation when it went, only while its own row is not there; what is said under one that did not go stands under its row once it has one |
| `TranscriptReaderCore+Sight.swift` | The replies with a line or attachment in sight and those whose final block the reader reached, across the whole held document on either screen, with one reading action per visible reply in document order |
| `TranscriptReaderCore+Stretch.swift` | The part of the conversation the text document holds: formed around what the reader seeks, their place or the newest words, slid a step at a time as they move and never while the page is hidden (`isSeen`), never across rows that are missing, which it says it nears, widened for a command that needs more and saying whether it got it, kept while words are selected but for a far jump, which lets the selection go instead of joining the two, the whole conversation while the reader's window asks for all of it |
| `TranscriptReaderCore.swift` | TextKit document edits on the stretch a reader holds, the reader's place held by line while the document lays out in timed slices, and by the first text in sight outside a hosted view that changes height, at the end too when a view arrives or changes height in a chat whose new answer is being read, eased or at once (`grown`, until the next words; with no new answer the end is held, so a conversation opens at its newest line; a view that runs past the end leaves the reader not `atEnd`), a table turned to its other look here (`turning`) held by its top while that is in sight and by the words after it when not, brought down only when nothing of it would be left in sight, paced reveal, folds and hosted views; paragraphs fitted to the reader's own width and, on the Mac, given the window's own inks |
| `TranscriptReaderRules.swift` | Platform policy inputs for transcript readers, including how many lines a reader keeps drawn past the window (none given: the whole conversation) and how an answer's words come (none given: as they are written) |
| `TranscriptRenderer+Direction.swift` | The direction of each paragraph, list tabs from its leading edge, code in logical order and the user's paragraphs in one trailing bubble through a width change |
| `TranscriptRenderer.swift` | `TranscriptRenderer`, `TranscriptLook`, `TranscriptOwnLink` (a fold's, and the line of what the user held over a message): a block as styled paragraphs on the press, shared header and provenance heights, and each platform's look, the Mac's whole look here so the body's press and the window draw a paragraph alike, its inks travelling and kept by name (`name`) and drawn as the window's own (`ink`) |
| `TranscriptRevealMapping.swift` | Parser-position glyph cuts shared by Mac and phone transcript renderers |
| `TranscriptRow.swift` | The row a conversation's face is built from, the same on the Mac and the iPhone, and its groups: tool runs, mirrored cards, replies, the reply that hosts a run's cards, and the window of latest rows a reader holds |
| `TranscriptRowFace.swift` | Mac-owned presentation of one row, everything drawn beside it included, carried to whoever shows it |
| `TranscriptSaid.swift` | `TranscriptSaid`: whether what was taken from a conversation (`InHand`) still stands in its messages, by exact block offsets for a phone selection, otherwise by the letters and digits they print and are written with, line by line, so a mark, a bullet or a space never decides it; one judgment for the window that holds it and the body that sends it |
| `TranscriptStretch.swift` | The conversation a reader has been sent, and the stretch of it held in the text document: found by paragraph, message or fold, measured in estimated lines, formed around a place, slid as the reader moves, never across a place where rows are missing, and turned into the document's own edits |
| `TranscriptTableContents.swift` | A transcript table read once for every door: its styled cells, the same cells as plain words for sorting, copying, charting and reading each value with its labels, the side each column sits on (numbers and dates trailing), and the chart it can be seen as (`TableChart`) |
| `VoiceNoteBubble.swift` | `VoiceNotePlayback`, `VoiceNoteBubble`: Mac/phone voice-note face; original audio, playback that lives as long as its holder and yields to an open microphone, and expandable transcript |
<!-- END GENERATED BLUEPRINT -->

### NativeAgentShared/DeviceSync/Zone

Directory: `Modules/NativeAgentShared/Sources/NativeAgentShared/DeviceSync/Zone/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentShared/Sources/NativeAgentShared/DeviceSync/Zone/ -->
| File | Owns |
|---|---|
| `CloudKitDeviceTransport+Zone.swift` | The conversation's zone in iCloud: laid, read after a place, written whole or not at all with only the fields already deployed, and the one bell in it that wakes the other device |
| `UserPen.swift` | The one way the user's own message is written into the conversation's zone, by the phone app and its share sheet alike: whole with its files under its own name, words too long for its record in a file beside it, changed or taken back only until the Mac has taken it, and what stands there now handed back |
| `ZoneDatabase.swift` | The one SQLite handle under a zone store: a statement run whole, and a write two processes cannot interleave |
| `ZoneFailure.swift` | What iCloud says about the conversation's zone that changes what a device does next |
| `ZoneLetter.swift` | A letter between the Mac and a phone: its message in the record, or, when it is long, in a file beside it that is taken away with it |
| `ZoneMessage+Reading.swift` | The saved row, the message as sent and the conversation inside a body, read field by field there while their own decoding stays exact: a row stands with words or an author, a message and a conversation with their name |
| `ZoneMessage.swift` | What a message's record says: the words as sent, the row the Mac saved, how far an answer has grown, how it ended and which file holds the whole of its words, when each step happened, and its files by their numbers, where one that was taken back leaves its number empty, and the phone it was said from, when the app said it |
| `ZoneName.swift` | The names both devices work out for themselves: the pairing's zone, a message, its files, its answer, a conversation, the newest rows, what stands now, one of the agent's pages, a device, a letter and the bell |
| `ZoneNow.swift` | The Mac’s name, what waits, when the pages went, which requests they answered and where the user reached by saved reply ID. |
| `ZonePage.swift` | One of the agent's pages as it lies in the zone: its id beside its snapshot, packed, so a page a phone already holds is never opened again |
| `ZoneRead.swift` | One page of what changed after a place, and the place it reaches; a page that could not be fetched is no page |
| `ZoneStore+Laid.swift` | What the Mac last wrote for each thing and what it knows beside the saved row, so only what differs is written again; a finished save acknowledges what it sent and leaves what was noted meanwhile, and each row keeps what it was drawn from, so it is drawn again only when that differs, and what differs finds its conversations |
| `ZoneStore+Search.swift` | The phone's local index of visible words and file names, filled as records are read and invalidated by replacement. A page walks by date and record name, opening only candidates and records not indexed yet |
| `ZoneStore.swift` | The conversation as one device holds it: every thing, and the place it was read to, saved together, so two processes can never both write a place |
| `ZoneThing+Bounds.swift` | What one record holds: the most a body may weigh, the part of it a row and a message may take, and words cut at a whole character |
| `ZoneThing+Light.swift` | A message as a phone keeps it: without a step's input and its result's words, still provable by the seal the Mac put on the whole |
| `ZoneThing+Reading.swift` | A body is read field by field by its own type: a field that is missing or of another shape is left empty, a list keeps its positions, and only what is no JSON object at all cannot be read |
| `ZoneThing.swift` | One thing in the conversation's iCloud zone: its name for life, what it is and whose hand holds the pen |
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
| `make-generated.js` | ability `make-generated`: Put the pictures an image run made on the Make shelf with make.add, keeping their prompt, model and requested ref, and say of each picture whether it is on the shelf, kept only as its file, or not made. |
| `music-library.js` | ability `music-library`: Read Music playback state and observed timing; page typed playlists and sorted, filtered library/search results with totals, without opening Music. |
| `music.js` | ability `music`: Play, pause, stop or skip Music; bound play with seconds through the native player call, resolve an exact library track, and read playback through music-library. |
| `native-carry.js` | ability `native-carry`: Carry one movement through one app window or one tab of my own: read it, think the next steps with that window and that aim alone, act, read what came of it, and go on to its end or to the first thing that is mine to choose. |
| `native-chrome-history.js` | ability `native-chrome-history`: Read Chrome's Default profile history from a private snapshot: recent pages, title/URL search, or the most visited domains since a time. |
| `native-cognition.js` | ability `native-cognition`: Draw my cognition reading, controls and evidence from the resident mind's packet. |
| `native-desk.js` | ability `native-desk`: Draw the Desk from its packet: the selection, what I'm on now, what I made and the table, what is next, what is set aside, what is over by day, then timers, the night and my own upkeep. |
| `native-diagnostics.js` | ability `native-diagnostics`: My Diagnostics page: what needs attention first and every other check folded beneath, from Doctor's measured verdicts, and my words for Desk and Activity checks, Doctor asks, storage and speech cards. |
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
| `native-notes.js` | ability `native-notes`: Apple Notes: find, read, create, update and delete notes, and make folders, through the app's own scripting, with named read gaps and recovery wording for every refusal. |
| `native-personality.js` | ability `native-personality`: Draw the Personality page from the persona owner's packet: who I am, my persona documents, what lately came into mind or left it, how I am becoming, and my dreams. |
| `native-turn-digest.js` | ability `native-turn-digest`: Digest pre-redacted turn evidence through the Memory route and propose a judgment for the stem to verify. |
| `notice.js` | ability `notice`: Notice a scriptable app arriving; offer once per bundle and version. |
| `presentation-copy.js` | ability `presentation-copy`: Automated conversation titles, over sanitized native presentation facts. |
| `studio-canon.js` | ability `studio-canon`: Propose canon tending from neutral recurrence, production-pull and membership facts, with reasons and the next silence deadline. |
| `telegram-commands.js` | ability `telegram-commands`: My Telegram command menu, help, and memory-command reply words. |
| `telegram-model-picker.js` | ability `telegram-model-picker`: Pick the shared Chat model in Telegram. |
| `telegram-progress.js` | ability `telegram-progress`: My Telegram progress and status voice over sanitized native lifecycle facts. |
| `today-readout.js` | ability `today-readout`: Draw Today from current news: the answers they haven't read, what changed, then their day with what they said they'd do, and what they are counting on with what ended or broke it; the agent's own day folds into one row, and named source gaps close it. |
| `turn.js` | turn `turn`: My last clean thought, body, inner cues and private working memory lead every turn; I think, act and stream the answer. |
| `weather.js` | ability `weather`: Read current weather and daily temperature high/low, rain chance, wind, sunrise and sunset from Open-Meteo. |
| `workspace-readout.js` | ability `workspace-readout`: Compose Today, Music and helper workspace faces from native read facts, selecting only bound item and action keys. |
<!-- END GENERATED BLUEPRINT -->

## iOS Companion Map

### Companion

Directory: `iOS/NativeAgentMobile/Sources/`

`ContentView` mounts the conversation and `PhoneRoom` holds the drawer and what is open over it, drawn from `iCloudSyncEngine`.
`MobileTranscriptPress` owns the phone's Shared `TranscriptPress` and the
display frames its steps are laid in. `MobileTranscriptController` prepares input off main
through `MobileTranscriptPreparation` and submits it by reader ID.
`TranscriptReaderCore` asks the press for what is next after the version it shows,
lays it as TextKit edits and asks again; it asks for older paragraphs once its
opening ones are drawn. The controller joins the cancelled input drain
before removing the reader. See [Mobile companion](mobile_companion.md).

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Chat/ -->
| File | Owns |
|---|---|
| `ChatBox+Attachments.swift` | The draft chosen before permission or selection holds the preparation and takes the finished attachments, even while another conversation is open |
| `ChatBox.swift` | The draft on screen and the drafts still held by a choice: each belongs to one pairing and conversation, including a first draft waiting for its conversation |
| `ChatBoxView.swift` | The box as it is drawn and what stands above it: each part reads its own (the field its words, the keys what is running, the queue what waits), so nothing that lands elsewhere draws the field again; at accessibility text sizes a tall foot scrolls in the available room |
| `ChatChoices.swift` | The chat's options as forms over the Mac's model choice and this phone's file access, and both as every send from this phone carries them (`phone`) |
| `ChatDraft.swift` | What is in the box and not sent, kept by pairing and conversation with its photos, its files and what the user holds |
| `ChatHeader.swift` | The conversation's own header: whose it is or what it is called, what the agent is doing in it, the way to everything else, and the chat's actions with the options sheet |
| `ChatHeld+Earlier.swift` | What iPhone 0.6.28 kept under separate keys, read once into the one record and removed: waiting messages wait on, one the Mac never confirmed is looked for in the conversation when the current pairing's own list says it was sent there and otherwise waits for a tap, one the Mac called too old waits for the user, and what only its mailbox needed goes |
| `ChatHeld.swift` | The one saved record of what the user wrote on this phone: messages the Mac has not taken, unsent speech, drafts, reading places, taken-in shares and the identities of messages let go, always written together |
| `ChatHeldFile.swift` | The file behind the chat record: each write takes the newest record there is, however many were asked for while the last one was written: attachments first, then the record in one write, then the files nothing names any more |
| `ChatModels.swift` | Chat values, runtime controls and Mac transcript projection onto ChatMessage |
| `ChatNotices.swift` | The chat's notices under its header (sync, chat, spoken reply, and a conversation that could not be read), newest first in the phone's notice lane; the store's shared-item notice said in the user's words when this install has no shared storage, its cause kept for Diagnostics |
| `ChatPresentation.swift` | Phone attachment previews |
| `ChatQueue.swift` | The messages waiting to go, above the words in the box: the next one, what it waits for, and what can be done with each |
| `ChatSample.swift` | The made-up conversation a debug build shows when it is launched with `-chatSample`: its messages, records, approvals and queue |
| `ChatStore+Conversation.swift` | What the open conversation shows: its records, the user's words the Mac has not taken yet, and what is being answered |
| `ChatStore+Drafts.swift` | What is typed and attached but not sent: saved as it changes, by pairing and conversation, and left with the Mac it was written for |
| `ChatStore+Held.swift` | Reading the saved chat, as often as it takes, and writing it: everything changed in one step goes to disk in one write |
| `ChatStore+KeptReplies.swift` | A reply typed into a notification, kept in this app's own preferences from the moment it is typed until the saved chat holds it, then given its turn in the conversation’s send queue inside the notification callback |
| `ChatStore+News.swift` | What a change in the open conversation means here: words as they come, an answer that is finished, even at its first sight, a message that joined another and one that ended without an answer |
| `ChatStore+Outgoing.swift` | What becomes of each message the user wrote here: what stopped one and starts it again, how far it got by its own record, and what the user wants of it |
| `ChatStore+Pairing.swift` | A confirmed change of Mac: what was written for the earlier pairing stays with it, stopped and copyable, every wait on it ends, and the chat starts clean for the new one |
| `ChatStore+Sending.swift` | Sending: kept here first, then on its way in the order it was said, with where a spoken answer was cut short before it; Send now, Answer again and Stop |
| `ChatStore+Sessions.swift` | Which conversation is open on this phone: another one opens at once from what the phone holds, or a new one starts; ours is the one the Mac names, begun here only when the Mac has said that none exists, and never the one the user started |
| `ChatStore+SharedInbox.swift` | What the user shared from another app and has not gone yet: each a message in the line of the conversation it was shared to |
| `ChatStore+Steps.swift` | One change at a time for each message on its way: written with its exact envelope saved first, looked for after a whole read when iCloud did not say, moved, taken back or stopped, and what the user wants of it kept until iCloud has confirmed it |
| `ChatStore+UnsentSpeech.swift` | The conversation speech belongs to, and spoken words from the moment they are recognised: saved there under the identity they are sent with, the outgoing message in one step with what was in the box at the press, or left with the reason until the user sends or discards them |
| `ChatStore.swift` | The open conversation on this phone: which one it is, and the parts of the one saved record of what the user wrote here |
| `ChatTranscript.swift` | The conversation itself, from the shelf's own copy before anything syncs: what the transcript draws, what its presses do, the words for when there is nothing yet, and Latest |
| `ChatView+ConversationEvents.swift` | Spoken replies and resuming at the reading place while the foreground receiver brings changes to the shelf |
| `ChatView.swift` | The chat put together from its header, notices, transcript and box, none of which this draws again; its own work is going to a conversation, or to one message in it (once its history is here, or said to be gone), and which one is open |
| `ComposerUITextView.swift` | UIKit editor width, and the one word that its height changed: a letter that leaves the height alone lays out nothing around it |
| `ConversationApprovals.swift` | The approval IDs that keep a waiting question in the phone transcript |
| `MobileAgentThreadView.swift` | A contact's conversation, each of our messages with what became of it under it, and the message form whose send and check speak of that message alone, over the signed Mac owner |
| `MobileAttachmentMenu.swift` | Phone camera, photo and file choices and their presentations, each returning to the draft that opened it |
| `MobileChatComposerField.swift` | Composer draft field, layout and focus binding |
| `MobileChatDraft.swift` | The phone composer's draft, with what the user holds as they write: a letter typed stays in the field, and only words put in from elsewhere draw it again |
| `MobileComposerTextView.swift` | UIKit text and focus for the composer, with the starting draft and selection carried through a delayed paste |
| `MobileHeldLine.swift` | What the user holds as they write on the phone, on one quiet line inside the box, let go by its x |
| `MobileLocalStorage.swift` | The phone's small saved records off the main thread: defaults values, atomic files and voice recordings |
| `MobileSentMessage.swift` | A message of ours in a contact's thread with one quiet line under it: when it went and what became of it, saying more when pressed |
| `OutgoingAttachments.swift` | The one protected file behind each attachment of a saved message or draft: written before the record, read back into it, and let go with the last record that names it |
| `OutgoingSend.swift` | What the user wrote here, its local save receipt kept only in memory, and what waits until the Mac has it: the pairing and conversation it was made for, what they held, the exact envelope that may already be in iCloud, how far it got, why it stopped and whether they took it back; one that was taken back goes again under a new id |
| `OutgoingStop.swift` | Why a saved message stopped, in the words shown beside it, and the one signal that starts it again |
| `PhoneCamera+Permission.swift` | The camera permission a photo needs, for the message box and the agent's own ask: asked once, after a line of what it is for |
| `PhoneCamera.swift` | Native camera picker and image selection delivery |
| `UnsentSpeechCard.swift` | One message that was not sent, above the composer: the reason, its editable words, Send and Discard |
| `WaitingCard.swift` | What waits on the user, above the composer: the Inbox's own rows one at a time with their answers the full width of the hand, one line while the user is typing, gone when the row is answered here or anywhere, and nothing at all when nothing waits |
<!-- END GENERATED BLUEPRINT -->

#### Advanced

Directory: `iOS/NativeAgentMobile/Sources/Advanced/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Advanced/ -->
| File | Owns |
|---|---|
| `AgentPage.swift` | The agent as one page: who they are, what they may reach and do, the pages they made and the tools that show how they work, laid out as the Mac's layout asks when it has one |
| `DiagnosticsView.swift` | Mac diagnostics face, how long each step of the last messages took, and phone push, verification, refusal and connection evidence, and the developer cause behind the notices that record one (direct wake setup, the Mac announcement, an incomplete alert record, sharing from other apps, an unfinished pairing, the Mac pairing key's last failed read) |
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
| `AliveConnection.swift` | Mac connection facts and update link in Chat and Settings, pairing guidance and snapshot freshness |
| `AliveControls.swift` | The presence dot, search, status notes and their worded action, the glass plate and the page's control tint (the text ink, never the haze), and the haze setting |
| `AliveNotice.swift` | The phone's one notice: a quiet glass plate pinned under a header or in the flow (words in the text and secondary inks, the trouble ink only on its glyph when it needs attention, never a painted strip; pinned, its words are height-bounded and scroll inside it), its worded actions wrapping under the words, dismissal and "more" fold; the notice lane that shows one of several (newest or most actionable first) and folds the rest; the Mac sync notice drawn on it, and `macSyncErrorBanner()`, which holds one dismissal for a whole stack whose pages pin that notice under their header |
| `AlivePage.swift` | The one header law (a tab's root: one row pinned at the top, its title, its line beside it when it fits and under it when not, its controls trailing, the sync notice under it, the list starting a small step below; a pushed page: its title in the list under the navigation bar, the sync notice pinned under the bar), the native list page, its list environment, the shared faces' insets and answer fill over the one table of materials, and scroll-edge fades |
| `AlivePalette.swift` | The haze's own light (the room glow, the presence dot and the thinking shimmer, never a control's tint) and the phone page metrics, the tab header's insets and every list row's insets among them; the palette itself is `AlivePalette` in `NativeAgentMobileTheme.swift` |
| `AliveRoom.swift` | Phone room and chat-driven mood presenting the shared `HazeView` |
| `AliveWords.swift` | Count and identifier wording for phone screens |
| `Haptics.swift` | The phone's gate on `NativeAgentTick`: silent while the phone hears the user, and the ticks of a message sent and a reply finished |
| `NativeAgentDesign.swift` | `NativeAgentAppearance`: the phone's color-scheme control |
| `NativeAgentMobileTheme.swift` | `AlivePalette`, the phone's names for the shared inks, answer fill and washes (`NativeAgentMaterial`) with the surfaces only the phone has (plate fill, highlight, rim, solid surface, its quiet fill and hairline), plate glass, spacing, radius and layout, and the card presentation; compiled into the Share extension too, whose four `Colors` names read the palette |
| `SystemToastBar.swift` | Phone toast presentation and dismissal |
<!-- END GENERATED BLUEPRINT -->

#### Inbox

Directory: `iOS/NativeAgentMobile/Sources/Inbox/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Inbox/ -->
| File | Owns |
|---|---|
| `ActivityView.swift` | Phone Activity and Inbox review, signed decisions and navigation |
| `InboxAction+Phone.swift` | Signed phone Inbox action identity and stamping |
<!-- END GENERATED BLUEPRINT -->

#### Launch

Directory: `iOS/NativeAgentMobile/Sources/Launch/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Launch/ -->
| File | Owns |
|---|---|
| `ContentView.swift` | The phone's shell: the conversation as the whole screen with its drawer, both standing side by side with the opened thing on a wide one, and the app's own upkeep while it is on screen |
| `NativeAgentActivityNotificationCleaner.swift` | Which delivered alerts are settled and can leave Notification Center |
| `NativeAgentDeepLinkSendHook.swift` | One-shot staging and delivery of launch text |
| `NativeAgentLaunchArgumentPresentation.swift` | Launch argument decoding for pairing |
| `NativeAgentMobileApp.swift` | App scene, service bootstrap and process launch hooks |
| `PhoneAsk.swift` | The line said before iOS's own dialog for notifications, the microphone and the camera: what the permission is for and that iOS asks next, one button, once a launch, over whatever is on screen |
| `PhoneDestination.swift` | One typed place an alert, a card or the widget opens: a page, a conversation or one answer in it, a Desk task, a request, an ask for a photo or a place, or an Inbox item, with the pairing it came from and when it was sent; work saved to be opened by an earlier version opens its conversation, or Today when it had none |
| `PhoneDestinations.swift` | The one destination being opened, saved until it is reached: held through unlock, pairing and the Mac's next reading, and ended on arrival or with a line that says why not |
| `PhoneLaunch.swift` | When this process began, for the time to its first drawn conversation: the system's own start, or the app's first line when the system warmed the process before it was opened |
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

#### Made

Directory: `iOS/NativeAgentMobile/Sources/Made/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Made/ -->
| File | Owns |
|---|---|
| `MadeBoard.swift` | A board from Make as its drawing, fitted to the screen and pinched as large as it needs to be read |
| `MadeFetch.swift` | One thing being opened, the same one for everybody who opens it: the phone's own copy at once; a file on a message brought from the conversation in iCloud, a Make piece asked of the Mac in case it has a newer one; one bringing at a time, which outlives the screen that asked and is shown whole or not at all, one only seen in the conversation is brought quietly and not counted among what was opened; and what stopped it said beside what is already here |
| `MadeFileView.swift` | A real file drawn as itself: a picture and a movie on their own stages, where an area can be held, a page by the shelf's own rule (`OfflinePage`), its links opened outside, one that can't be drawn by it said, words as a document, a board as its drawing, everything else in the system's Quick Look |
| `MadeMovieStage.swift` | A made movie filling the phone with the system's own controls: an area of the moment it stands at held by a press and a drag, which stops it there; the same cut reopens standing at that moment with the area drawn, which goes as soon as it plays on |
| `MadePictureStage.swift` | A made picture filling the phone: fitted whole, zoomed by a pinch or a double tap where it was tapped, an area of it held by a press and a drag (`SpotHold`), where the next version opens, until a tap lets it go; one that can't be drawn said |
| `MadePieceLeaf.swift` | A piece from Make standing in a page at its small size: what it is in plain words, its picture once the file is on this phone, and the whole of it when touched |
| `MadeShelf.swift` | The files the phone opened lately, whole and on this phone for the pairing they came from: a newer one is laid beside the one it follows and takes its place in one write of its record, so a file being shown or shared stays; kept out of backups, and what was followed, what nobody can name and the oldest past the room they have go when the app next starts, before anything is shown |
| `MadeThing.swift` | One thing the agent made or sent, as the phone names it: a file on a message or a piece of Make, what it is called and its kind; how the phone draws it once the file is here, and as what the user holds when they point at it |
| `MadeThingView.swift` | A made thing filling the screen: what the conversation already showed of it at once, then the real file, drawn as itself, with the system share sheet on that file, one line for what could not come, and an area held on it taken to the conversation as what the next words are about |
| `MadeThumbnail.swift` | The small size of a thing whose file is already on this phone, drawn from the file itself |
| `SpotHold.swift` | `SpotHold`: a finger held still and then dragged over a picture or a movie on the phone, drawn as the area it takes and handed on as parts of the whole when it lifts, with a movie's moment; the area that is held stays drawn, at one width however far the picture is zoomed (`SpotHolding`, what the place that shows it knows of it) |
| `iCloudSyncEngine+Made.swift` | One part of a Make piece asked of the paired Mac by a signed action, refused in plain words when the Mac cannot send it |
<!-- END GENERATED BLUEPRINT -->

#### Pages

Directory: `iOS/NativeAgentMobile/Sources/Pages/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Pages/ -->
| File | Owns |
|---|---|
| `FaceActOutcome+Phone.swift` | Phone action failure with dispatch effect evidence |
| `FaceRouter.swift` | Shell link handling for faced pages: a page pushes onto the one in front, anything else goes through the room |
| `MobileDemandFacePage.swift` | On-demand page item and its navigation |
| `MobileDeskBoard.swift` | Table board drawing, note edits and settlement |
| `MobileDocumentPage.swift` | Signed document demand and native reader mounting |
| `MobileFaceDestination.swift` | Typed destination and navigation within the phone page stack |
| `MobileFacePage.swift` | Mounted phone page shell and page stack |
| `MobileFaceRow.swift` | Phone row rendering and link handling |
| `MobileFaceRows.swift` | Remote page rows, a row that only the Mac can open drawn as words, and the table and pieces of a page at their small size |
| `MobileLocalFaceOwner.swift` | Local phone page and document reading contract |
| `MobileLocalFaceRows.swift` | Read-only rows using the local phone owner |
| `MobileRemoteFaceDoor.swift` | Phone page reading, release and action dispatch |
| `MobileRowPage.swift` | One row of a page opened by itself, with its own actions, for an alert or a link that names it |
| `MobileTablePage.swift` | The table filling the screen, on what was asked for or whole, with everything on it as a list one touch away |
| `MobileTableSlice.swift` | Canvas preview of a Table slice |
| `RunDetailView.swift` | Saved run detail uses the signed document door and shared TextKit renderer |
<!-- END GENERATED BLUEPRINT -->

#### Pairing

Directory: `iOS/NativeAgentMobile/Sources/Pairing/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Pairing/ -->
| File | Owns |
|---|---|
| `AgentNameCache.swift` | The agent's display name as this phone keeps it for its pairing: written by `remember`, read once when a pairing is taken up (`recalled`), and held after that by the sync engine |
| `PairingKeyRead.swift` | What the last read of the Mac's pairing key came to, and the one next step each outcome leaves |
| `PairingStore.swift` | Phone identity, Keychain transactions and the current Pair screen request; checked pairing evidence governs sense/delivery retention |
| `PairingView.swift` | Pair with Mac shows the key check, this phone’s code while asking, comparison only on a pending reply, and what to do if no answer comes |
<!-- END GENERATED BLUEPRINT -->

#### PhoneRequests

Directory: `iOS/NativeAgentMobile/Sources/PhoneRequests/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/PhoneRequests/ -->
| File | Owns |
|---|---|
| `PhoneAsks.swift` | The agent's asks on screen: one at a time above the composer with the question, its one yes, a no and the way to the next, and the camera, the photos or the yes it opens to; closing one leaves it waiting |
| `PhoneRequestSheet.swift` | Consent and input presentation for phone requests |
| `PhoneRequests+Asks.swift` | What the agent asks the user for on this phone, a place or a photo: it waits here until it is answered or taken back, opens straight to the camera, the photos or the yes, and stays when putting it together fails |
| `PhoneRequests.swift` | Signed phone requests: kept until answered, their device effects and the results sent back; a change belongs to the open session that read it |
<!-- END GENERATED BLUEPRINT -->

#### PhoneSenses

Directory: `iOS/NativeAgentMobile/Sources/PhoneSenses/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/PhoneSenses/ -->
| File | Owns |
|---|---|
| `PhoneBodyReadings.swift` | Wake-only body readings; network and photo callbacks own pending queries |
| `PhonePlaces.swift` | Opt-in places and the letters of arriving and leaving; each is kept until the zone no longer holds it, which is the Mac having taken it |
| `PhoneSenses.swift` | Opt-in senses as a state: the newest reading of each, its setup and the day's beginnings of movement, kept for one pairing and written into this phone's own record once a wake's readings are in |
<!-- END GENERATED BLUEPRINT -->

#### Push

Directory: `iOS/NativeAgentMobile/Sources/Push/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Push/ -->
| File | Owns |
|---|---|
| `MobileNotificationActions.swift` | Checked decisions and authenticated replies, kept and sent without opening Chat |
| `NativeAgentAPNSEnvironment.swift` | Development and production APNs environments |
| `NativeAgentAPNSEnvironmentResolver.swift` | APNs environment from the provisioning profile |
| `NativeAgentBridgeNotificationScheduler.swift` | Signed bridge alert admission and receipt; CloudKit renders every alert |
| `NativeAgentMobilePushDelegate.swift` | APNs registration and remote transport recovery |
| `NativeAgentNotificationDelegate.swift` | Foreground notification presentation, response handling and opening a chat or digest without claiming sight of an answer |
| `NativeAgentNotificationDelegatePresentation.swift` | Foreground interruption and response routing policy |
| `NativeAgentPushRecovery.swift` | Background execution, push recovery and settlement |
| `NativeAgentPushTokenSyncCache.swift` | Pairing-scoped push token registration receipt |
| `NativeAgentRemotePushCompletionGate.swift` | Once-only remote push completion and applied data |
| `PhoneAlerts.swift` | The three dated facts an alert needs on this iPhone: this iPhone's permission and iCloud's two registrations, each missing one named with its remedy |
| `PushReceiptLedger.swift` | On-device APNs delivery receipt recording |
<!-- END GENERATED BLUEPRINT -->

#### Room

Directory: `iOS/NativeAgentMobile/Sources/Room/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Room/ -->
| File | Owns |
|---|---|
| `PhoneCommands.swift` | The Mac's shortcuts on an iPad's or iPhone's keyboard: places, the search, a new conversation and what the composer does |
| `PhoneConversations.swift` | The conversations in the drawer: the main one, the ones kept at hand and the rest by when they last moved; choosing one stands in it, and letting one go from hand says what the Mac answered |
| `PhoneDrawer.swift` | The drawer: the table and recent things, the conversations and the agent, with one search under the thumb over all three |
| `PhoneDrawerSlide.swift` | The conversation with its drawer beside it out of sight: both move together under the finger, and a touch on what is left of the conversation puts the drawer away |
| `PhoneDrawerSwipe.swift` | The swipe that brings the drawer under the finger and puts it away: sideways moves only, never over something that scrolls sideways itself, and never while words under it are selected |
| `PhoneFront.swift` | What only the thing in front draws, the conversation or whatever is open over it: the agent's asks for this phone, short words from the app, and going where an alert or a card leads |
| `PhoneReach.swift` | Where a link leads on this phone: a conversation, a request, a thing opened whole, a site, or only the Mac; a row whose link leads only to the Mac is drawn without it, so it does not look tappable |
| `PhoneRecentThings.swift` | What the agent made or sent lately and what the user opened on this phone, newest first, small; touched, each fills the screen from where it stands |
| `PhoneRoom+Places.swift` | Going to a place from anywhere: a link in a page, an alert, a card, the Lock Screen or a launch, each to the conversation, the thing it names, or plain words when only the Mac has it |
| `PhoneRoom.swift` | The phone's one screen: the conversation, its drawer, and what is opened whole over it, or beside it on a wide screen; one stack holds what is open whatever the width, one mover at a time brings the screen to it, a thing is in front once it has appeared, and closing goes back to what was under it |
| `PhoneSearchHit.swift` | The dated message or file found on this phone, opened from the very record that matched, over the conversation that stays where it was |
| `PhoneSearchResults.swift` | What a search in the drawer found, on this phone and with no signal: things and the table's rows, what was said and the conversations, the agent's pages and what stands on them; looked for off the main thread, with the last finds standing until the next are here |
| `PhoneThing.swift` | Anything that opens whole on the phone: a made thing, a table or a view from the conversation, the table, a page, the agent, Settings or one of the kept tools; what it is called and which of the Mac's readings it draws from |
| `PhoneThingAnchor.swift` | Where a small thing stands on the screen, so that opened whole it grows from there and closed it goes back |
| `PhoneThingView.swift` | What is opened, whole, with its way back; a table or a view from the conversation drawn at a readable size, the table's rows shared as a real sheet |
<!-- END GENERATED BLUEPRINT -->

#### Settings

Directory: `iOS/NativeAgentMobile/Sources/Settings/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Settings/ -->
| File | Owns |
|---|---|
| `PhoneLocalSettings.swift` | Owner-declared local controls; signed requests read current owners and use consent sheets for raises |
| `SettingsViewFull.swift` | Device settings, appearance and release version; shared refresh/availability; push diagnostics in Status; a phone setting whose write throws while its readback still shows the earlier value is answered as a refusal, said once |
| `TrustPolicy.swift` | Mac control policy received for the phone's Mac Tools page |
<!-- END GENERATED BLUEPRINT -->

#### Shortcuts

Directory: `iOS/NativeAgentMobile/Sources/Shortcuts/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Shortcuts/ -->
| File | Owns |
|---|---|
| `MobileAppIntents.swift` | Named-agent Siri and Shortcuts actions: Ask and its reply, approving a request, the agent's status and the voice press |
| `MobileIntentRuntime.swift` | Paired Shortcuts agent validation, the outcome of the one message a Shortcut sent, looked for by its own name, and approval settlement, on pages the Mac is asked for when this phone does not hold the request |
<!-- END GENERATED BLUEPRINT -->

#### Sync

Directory: `iOS/NativeAgentMobile/Sources/Sync/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Sync/ -->
| File | Owns |
|---|---|
| `MacSnapshotFreshnessBadge.swift` | Group rebuild failure and phone snapshot freshness display |
| `MacSnapshotRead.swift` | Mac capture revision and decoded payload |
| `NetworkPathObserver.swift` | Phone network path reachability and change publication |
| `ProviderControlsRefreshOutcome.swift` | Checked provider controls refresh and its feedback |
| `SettingsSnapshotRefreshOutcome.swift` | Per-field settings snapshot refresh result |
| `SyncError.swift` | Phone syncing, delivery and persistence failures |
| `iCloudSyncEngine+Actions.swift` | Signed submissions, verified response settlement and event-held action waits |
| `iCloudSyncEngine+AgentThreads.swift` | One contact's thread and what became of a message sent to them, asked of the Mac by the message's identity; the newest reading by its revision stays, however late an older one lands |
| `iCloudSyncEngine+Commands.swift` | Signed phone commands for Mac controls, settings and provider selection |
| `iCloudSyncEngine+FaceReads.swift` | Signed document and structured page demands, revision-checked cursors and owner release |
| `iCloudSyncEngine+ProviderSnapshots.swift` | Provider catalog, model group and controls refresh |
| `iCloudSyncEngine+SettingsSnapshots.swift` | Settings and Trust snapshot refresh |
| `iCloudSyncEngine+Setup.swift` | Paired snapshot directories, observers and delivery setup |
| `iCloudSyncEngine+SnapshotReading.swift` | Local CloudKit cache reads, strict document decoding and per-file read health |
| `iCloudSyncEngine+Snapshots.swift` | Revision-checked bundle and per-file snapshot adoption |
| `iCloudSyncEngine+Transactions.swift` | Signed envelope retention, pairing reconciliation, mailbox recovery and completion-held persistence |
| `iCloudSyncEngine.swift` | Published phone snapshots, pairing lifecycle and delivery clocks |
<!-- END GENERATED BLUEPRINT -->

#### Sync/Conversation

Directory: `iOS/NativeAgentMobile/Sources/Sync/Conversation/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Sync/Conversation/ -->
| Source | Responsibility |
|---|---|
| `BackgroundTime.swift` | Time to finish what the user started after they lock the phone or leave the app |
| `ConversationFiles.swift` | A message's file brought from iCloud: held to the size and hash its record names before anyone sees it, kept under that hash for its pairing, and laid where it was asked for only while the phone still belongs to that pairing |
| `ConversationReader.swift` | Reads the phone's own store off the main thread: the live end and a page around a named message, joined where they meet, the spoken question and its answer, the list, whether the Mac said no conversation exists yet, a search, a file and the last few trips |
| `ConversationRecord.swift` | One form for the structured text a saved row carries, so the same row always reads the same, without a step's input and its result's words |
| `ConversationRoom.swift` | One conversation as its records stand: the saved rows, the answers still being written, what became of each of the user's messages and the ones the Mac has not taken |
| `ConversationShelf.swift` | Every conversation as this phone holds it: the live end at once, a separate page at the reading place, a search over all the words and where the user stopped reading; a change is told to that conversation's readers alone, and words that only grow go straight to the page they are written on (`grew`) |
| `ConversationTrip.swift` | When each step of one message's way happened, from the press to the answer drawn on this phone |
| `PhoneHand+Speaking.swift` | What this phone writes, and what became of it: a message said, changed or taken back through the one pen, laid in the store only where nothing newer was read; letters; and this phone's own record: whether someone is looking and at which conversation, which a message carries with it, the conversation they are speaking in, how long their last talks took and the newest reading of each sense, one save after another, ringing only when someone starts to look or asks for the pages |
| `PhoneHand.swift` | The phone's hand on the conversation's zone: the store it holds for its pairing, one read at a time after its place, the Mac's letters handed over in turn, the agent's pages that came, what stands now, whose newer pages are fetched while the app is in front, and whether the zone is there at all; when it is not, the Mac's key is read again, since the key names the zone |
| `PhonePages.swift` | The agent's pages as this phone holds them, each watched alone: read off the main thread out of the conversation's store, opened only when its seal is new, so one that moved redraws and the others stand; until the first one comes, the pages this phone last kept in one file |
| `ShelfLine.swift` | One projected message and its files from a sealed record. The same visible words feed the phone index, the matching excerpt and the opened message. A file hit carries its own slot and rendition |
<!-- END GENERATED BLUEPRINT -->

#### Sync/iCloud

Directory: `iOS/NativeAgentMobile/Sources/Sync/iCloud/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Sync/iCloud/ -->
| File | Owns |
|---|---|
| `ActionResponseWaiters.swift` | Signed action-response wait, arrival and settlement |
| `PairedMacClient.swift` | Pairing, transport and exchange, the one next step for an interrupted conversation, and stopping a turn on the Mac |
| `iCloudBridge+CloudKit.swift` | Reading while the phone is open: it says first that someone is looking, reads what came after its place in the conversation, and the Mac's key, presence and pages beside that, resting as long as iCloud asks |
| `iCloudBridge+Sending.swift` | Signing what this phone sends: the user's words go into the conversation itself, everything else as a letter |
| `iCloudBridge.swift` | This phone's side of the link: what the Mac's letters bring, each proved by the pairing key and handed to its owner, and the account's standing |
<!-- END GENERATED BLUEPRINT -->

#### Transcript

Directory: `iOS/NativeAgentMobile/Sources/Transcript/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Transcript/ -->
| File | Owns |
|---|---|
| `HostedEnvironment.swift` | What a view hosted in the chat (the box; a picture, a card, a table) draws in: its surroundings handed over once, and again only when how things look has changed (text size, appearance, VoiceOver, Reduce Motion, width class) |
| `MobileTranscriptAttachments.swift` | The phone's hosted attachment views on the Shared hosts: message and Inbox data, box, host, model and what each attachment draws, a movie, a document, a page or a 3D object as itself, a picture, file, table or shown view opened whole from where it stands, a shown view as its last drawing with its time or the words that it is on the Mac, what has not arrived in plain words, and a table whose rows make a chart (`TableChart`) turned to it and back by one press in its corner, its menu or for VoiceOver, left as its `TableLook` says |
| `MobileTranscriptBuilder.swift` | Off-main phone rows, the window of them a reader holds, and door inputs; the pictures its rows show, decoded before the rows are drawn; which own bubbles name their device, each own message's sending state as its own line; Shared press and the display frames its steps are laid in; the views' last drawings read off the rows |
| `MobileTranscriptController+EditMenu.swift` | The phone transcript's edit menu: reply to selected words or a saved answer, copy code, copy a message as text or Markdown, read aloud and answer again, with the same reading and stop on the transcript for VoiceOver |
| `MobileTranscriptController+Hand.swift` | The phone's way from the line above a return to its ask, or above a message to what the user held: its block a third down the glass, or the row of its table that has those cells, a table seen as its chart turned back to its rows first, its fold opened, the page around the named message brought in when needed, and said when it is not among them or came from outside the conversation |
| `MobileTranscriptController+Pictures.swift` | The pictures near what is on the screen, decoded off the main thread before the finger brings them into sight |
| `MobileTranscriptController+Reach.swift` | Going to the message a link names on the phone: a held passage returns to its own block and offset, a named row stands at the top of the page and lights briefly before the destination is let go |
| `MobileTranscriptController+Standing.swift` | Opening at the first unread answer once, holding a reader's place and reporting which saved replies appeared and which ends the user reached. |
| `MobileTranscriptController.swift` | The phone's glass on the Shared reader core: text view and scroll, press calls, the window of latest rows it holds and grows as the reader nears the top, earlier rows laid out one slice a frame with the reader's place held, a growing answer's words taken straight from the shelf (`grow`), its first paint counted from the process launch, and action links; own-message state changes spoken to VoiceOver |
| `MobileTranscriptFragments.swift` | The phone's user bubble (with its provenance line, as on the Mac) and code fragments; the shared delegate picks them |
| `MobileTranscriptSince.swift` | The first unread answer after the stretch the user finished. A saved bookmark is located by ID. Times place Today's activity between messages and describe the interval. |
| `MobileTranscriptStyle.swift` | The phone's transcript look (UIKit tokens at the reader's text size) for the press's Shared renderer, and action links, the line of what the user held over a message and the place a line of what the agent did opens among them |
| `MobileTranscriptView.swift` | The phone's conversation as one selectable document: the text view, its host handle and actions, the Inbox rows its cards show, and the bar below it, given what it draws once |
| `TranscriptAliveView.swift` | A movie or a 3D object in the phone's conversation while it is in sight, the app in front and nothing open over it: its file from this phone, else brought from the conversation once the network costs nothing, or at once when it is pressed, with how far it has come and what stopped it |
| `TranscriptTableView.swift` | The same table and selection in a phone reply and its sheet. A tap inspects the printed cell. Only Ask puts the reading in hand with its source message, block, row and column |
<!-- END GENERATED BLUEPRINT -->

#### TurnActivity

Directory: `iOS/NativeAgentMobile/Sources/TurnActivity/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/TurnActivity/ -->
| File | Owns |
|---|---|
| `PhoneGlanceFacts.swift` | The one thing for the user now, an ask this phone holds or else what the Mac last said waits, left for the widget when it changes, with the pairing it came from and never past it |
| `PhoneThinkingLight.swift` | Mac-published turn activity indicator and animation |
| `PhoneTurnActivity.swift` | What the agent is working on, as the Mac last said: the turns in each conversation and when each was last heard of |
<!-- END GENERATED BLUEPRINT -->

#### Voice

Directory: `iOS/NativeAgentMobile/Sources/Voice/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Voice/ -->
| File | Owns |
|---|---|
| `MobileReplyVoice.swift` | The Mac's chosen Apple voice at the best quality this iPhone has of it, or why it cannot be used; never another one |
| `TalkTimings.swift` | Elapsed times of recent talk exchanges on this iPhone's own clock, by exchange identity, with no words or audio, each told to the Mac once nothing more of it can be timed |
| `VoiceActivity.swift` | One phone voice Live Activity from admission to dismissal, with ordered changes and an end bound to that activity alone |
| `VoiceKey.swift` | The one voice key in the composer: hold to say one thing, tap to keep the line open and tap to end it, slide away to cancel; lit in the agent's own light by the voice it hears or speaks |
| `VoiceLine+Answers.swift` | One spoken question from local save through verified pickup or join, the answer's last playable phrase and the outcome kept while the line is open |
| `VoiceLine+Carrying.swift` | Recognised words on their way with what recognition doubted in them: saved as unsent under one identity first, then the outgoing message in one step and the cue, in the order they were said, or left unsent with the reason |
| `VoiceLine+Handoff.swift` | The open line and its Live Activity speak from the same question, the saved send and the audio actually left to play |
| `VoiceLine+Interruptions.swift` | What takes the voice line from the user: a call or another app, iOS restarting its audio, headphones going, the screen left during a hold. The words so far are kept, and on iOS 27 an open line a call ended opens again when the system says it may |
| `VoiceLine+Listening.swift` | One take from the press to its last word: its conversation and pairing held from the press, outside recording only with its Live Activity, recognition fed off the main actor, words carried at their pause on an open line and whole when a hold ends, takes landing in the order they were spoken |
| `VoiceLine+Session.swift` | What holds a voice line up and is let go with it: message receiving, the conversation spoken in as the Mac is told it, time in the background for an answer, the audio route and the Live Activity iOS asks for while the microphone is open |
| `VoiceLine.swift` | The phone's one voice line: every press comes through here, a hold says one thing and letting go sends it, a tap keeps the line open, a press while it listens ends it, sliding away cancels, and whatever interrupts it keeps what was said as the unsent message |
| `VoiceLineAudio.swift` | The phone's one audio route: a microphone with echo cancelled that checks the required activity at every start and follows the device, the answer spoken after it closes, or one reading aloud, never two at once |
| `VoiceLineSpeaker.swift` | One phone speaker for answers and brief local sounds, with only the answer's events reaching the phrase queue |
| `VoiceOutputController.swift` | Completed replies in Talk's phrase queue, on the foreground reading route, from the beginning or the verified place where the voice stopped |
| `VoicePermission.swift` | The microphone and on-device speech permission a press needs: known at once when given, asked once after a line of what it is for when not, and the reason when refused |
| `VoiceTake.swift` | One opening of the microphone: the conversation and pairing it was pressed in, its sound, the recognition it alone prepares and feeds, what was heard and how it ended |
| `VoiceWords.swift` | What is being said on the voice line right now, drawn as the user's own words at the end of the conversation, with why the line stopped when it did and the pairing it needs |
<!-- END GENERATED BLUEPRINT -->

## Executable Architecture Policy

`script/generate_architecture_blueprint.swift --check` checks source row
coverage, a table for every row, tables that are empty or filled whole, and
the file, marker and import rules in this block. `blueprintRoots` selects sources and bundled parts for the tables.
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
    {"id": "retired-example-oauth-callback", "files": ["docs/example_manifests/slack.json", "docs/example_manifests/gmail.json", "docs/example_manifests/google_calendar.json", "docs/example_manifests/notion.json"], "forbiddenPatterns": ["127\\.0\\.0\\.1:8765"], "caseInsensitive": true, "message": "example OAuth manifests must use current nativeagent:// callback URIs"},
    {"id": "retired-core-machinery", "roots": ["Modules/NativeAgentCore/Sources"], "forbidden": ["OperationalTransitionShadow", "personal_trace_shadow", "WorkshopTerminalOutcomeInterpreter"]},
    {"id": "retired-adaptive-effort", "files": ["Modules/NativeAgentCore/Sources/MacNerves/ApprovalInbox/ApprovalInbox.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/StructuredChatExecution.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Execution/TurnEngine+ToolLoop.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/ChatOrchestrationClient+Factories.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+TranscriptIngress.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+TranscriptAppend.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+TranscriptFailures.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+SessionIndex.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+StructuredChat.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Admission/AppActionEnvironment.swift", "Sources/NativeAgentApp/AppModel/AppModel.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Presentation/TurnsFacade.swift", "Sources/NativeAgentApp/Platform/AppApprovalTransactionEffects.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Approvals/ApprovalExecution.swift"], "forbiddenPatterns": ["adaptiveReasoningEffort"], "caseInsensitive": true},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner.swift"], "required": ["checkedRouteAdmission"], "forbidden": []},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Execution/TurnEngine+ContextPreparation.swift"], "required": ["provider.admissionReused"], "forbidden": []},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/CognitiveSubstrate+Maintenance.swift"], "required": ["persistMaintenanceTransition"], "forbidden": ["try await persistSnapshot(", "try await persistThoughtSeedFamily(", "try await recordReceiptChecked("]},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/SenseCore/TurnTrace/TurnTraceBus.swift"], "required": ["_FIFO<Queued>", "persistLane", "capacity: 4096", "func flush(turnId:"], "forbidden": []},
    {"id": "core-does-not-import-app", "roots": ["Modules/NativeAgentCore/Sources"], "forbiddenImports": ["NativeAgentApp"]}
  ]
}
```

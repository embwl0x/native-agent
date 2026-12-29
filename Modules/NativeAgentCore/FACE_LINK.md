# The face link

What crosses between the agent's process (the body) and the Mac window, and what each side may
assume. What each process is and owns is separate-face.md;
settings and secure entry add their own contract.

## The pipe

`BodyFaceProcess` starts the embedded window with `Process` and two anonymous pipes: its stdin
carries body to window, its stdout window to body. Only that parent and child hold the ends, so
there is nothing to register, authenticate or launch; stdout carries no logs. The body passes its
data root in `NATIVEAGENT_FACE_DATA_ROOT`, and `NATIVEAGENT_FACE_QUIET` when the window's process is
wanted without its main window.

`FaceLink.Connection` duplicates the handles it is given, closes on exec, and writes in one order.
`FaceEnvelope` has five kinds: feed, call (body to window), its reply, act (window to body), its
reply. A frame is its length, the header's length and the count of raw chunks (big-endian 64-bit),
one tag byte, a JSON header and the chunks. `Data` up to 4 KiB travels inside the header; larger
data is a chunk the header names. A bad length, tag, chunk or order, or a face value the registry
doesn't know, ends the connection. Both processes ship together: `attach` carries
`FaceEnvelope.protocolVersion`, and another version is refused with both numbers named.

Each side numbers its requests upward and the other refuses a number that does not grow. An act
names its operation with a UUID where its outcome may have to be asked for again; the link itself
never replays anything.

**No clock ends a wait.** Readiness, end of file, an error or an explicit cancel do. An idle open
pipe stays "connecting", with the window's own way to close, and no in-process route stands behind a
broken link.

**The record.** Both processes append to `diagnostics/FaceLink.log` through `FaceLinkLog`, each line
with its PID and role. The window writes every act, call, reply and received feed by name, key and
request, with a transcript's revision and a settings value's composers, and its own stalls as
`hitch` lines (one-renderer.md); the body
writes failed and refused acts and each disconnect with its whole cause. Payloads and search text
never enter it, and names and failures are redacted where they do. Up to 256 lines wait for the
writer, which counts what it had to drop. At [turnover](../../docs/runtime-storage-limits.md#rotating-feeds-and-captures)
the writer records `previous_not_kept` and the cause if it cannot preserve `FaceLink.previous.log`.
The window opens the record before its pipes. A failed write appears in the window and leaves the link open.

## Acts and calls

`NativeAgentEngine.faceActs` (`FaceActRouter`) answers acts: core commands go to their owners,
`BodyChatCommands` takes a send without any window, and what the app owns (conversation rows,
protected entry, OAuth, permissions, speech, updates) goes to the adapter installed with
`installPlatform`. Without that adapter an act fails with `body_adapter_unavailable`. No act reads a
feed slot to decide: authority and state are checked where it runs, whatever the window drew.

- An act's failure is its reply, with its code, message, cause and whether its effects are none,
  known or unknown (`WireFailure`). It never closes the link. Only end of file, broken framing or
  order, a pipe failure, a refused attachment or a side closing does.
- Cancelling an act that has not begun to be written withdraws it with no effects. After that the
  body stops the work, still settles, and the caller is told its effects are unknown; protected
  entry waits for the real reply. Leaving a view neither repeats nor undoes a write.
- A write answers with what was committed (`CommittedResult`), and a refresh that failed after it is
  a separate `publicationFailure` beside it, never a failed write.
- Calls go to the owner registered with `FaceCallRouter`; an owner that is not mounted answers with
  an explicit failure. A command that needs what the user is looking at reads that scope from the
  window, and is refused when there is none.
- `FacePresentationPart` on a turn names the connection an act came from, so what its tools show (a
  page, a picker, a sheet) returns to that window, and a turn that only touches data needs no
  window.
- An observation is one producer for each key, shared by its readers; the last to leave cancels and
  joins it, and a new reader waits until it has. Disconnecting releases every observation that
  window held and stops no turn.

Failures of what the user asked for stand in the view that asked, each dismissible, in order, and
one never replaces another. Leaving that view cancels its waiting requests and drops their feedback.
Failures the user did not ask about (a receipt, an arrival refresh) stand in the window's status
line.

**What a reply means.** Stop answers once the stop is durably recorded; the turn's own settlement is
the evidence that it ended. Retry answers with a refusal or the run it was admitted as, and missing
terminal evidence stays unknown. Send answers once the body has saved the message and registered
its place in the conversation. Publishing the shared conversation anchor proceeds separately.
A send carries its bubble's id. Replaying a taken message returns its receiving turn, even after
that turn ends. An untaken message keeps its place while live or held for recovery. The window
follows the id separately (`followMessage`) to the receiving turn and that turn's recorded ending.
Closing the window releases the wait. Until that ending, the window keeps the pages following
an accepted message, including the Make version at Send. Reopening resumes one subscription
per message without sending the words again. A card still awaits admission and can cancel its pending answer.
A run's detail reads the whole ledger, since a list's limit cannot prove a run absent. An export or a
picture made again is asked after by its operation id (`BodyFaceWorks`); one from before a restart
is unknown. At Send, before the body answers, the composer clears only the words and files that were
submitted, and a refused send puts both back. An act that edits a composer compares the revision it
read, so words the user already has there are never replaced (`prepareChatDraft`, `editComposer`).

## Where the user is

The window owns where the user is. `openConversation` and `startConversation` set it in the frame of
the act; `selectConversation` and `createConversation` then tell the body. Every way of going
somewhere, the agent's included, takes one `placeChoice` as it is made: a selection passed over
before it was sent is not sent, and an answer to an older choice moves nothing. A new conversation's
identity is made by the window and sent with `createConversation(session:)`, so what is typed there
belongs to it from the first letter, and a send waits until the body has accepted it. A refusal is
held on that conversation as its `ChatPlace`, with the reason, Try again and one step back. When a
provisional place gets its real identity, its draft, attachments, sent messages and send order move
in one call (`moveConversation`), wherever the user is by then. What was typed in a refused one
stays there, listed until it is sent or cleared; nothing else moves the user, and the window never
observes an empty conversation id.

`writing(session:, words:)` says the user is writing there: empty words at the first key or first
dictated sound, the words each time they rest, `nil` once the draft is empty, sent or left.
`WritingNotes` sends it for every composer, the body hands it to `HeldOpenings`, and detaching the
window lapses what it held. Its reply (`named(NamedThingFace?)`) is the one thing the words name, as
it stands now (`NamedThing`): an agent, a made piece, an open Desk item or a file open in a view, by
its own name said whole; two, or none, is `nil`. The window keeps it for the Presence card while the
draft still says that name. Nothing waits for the reply. A send carries the line the card showed
then (`SendRequest.cardShown`). Its optional `viewpoint` names the newest answer in sight and
any open action shown at the press.

## Before the body joins

The window starts first. The body starts it as soon as the data root is known to stand, and its
`attach` waits in line until there is a body to join (`BodyFaceProcess.join`). Every act made
meanwhile waits behind that attach, in order: nothing is lost and nothing is sent twice.

Until then the window draws what it last held (`HeldPicture`), from its own files in the data root
(`WindowPicture`): which conversation was open, the look, the conversation list, the rows of each
recent conversation with the user's place in it, and each page at rest. `FaceFeed.stand` puts those
values in their slots, and each stays only until the body posts its own settled one. Nothing live is
kept: what is unread, running or working, a page's values and tones, cards and approvals are blank
until the body says them; a card in a conversation stands as last read until that conversation's
answer, and secure entry not at all. A page stands on that same face, in its own scroll place and
folds, and its first live reading is a difference in it; a link pressed before then opens as that
reading arrives, if a row still offers it. What the user had not sent comes back with it: the open
place's with the first frame, every other place's read off the main thread, one with a message on
its way first. The files of the pages the user was last on, and of the conversations nearest to
hand, are read back off the main thread as the window opens, so going to one finds its picture in
mind. When the Mac asks for memory, those advance reads stop, cached pictures and parsed tables
are released and the window can let go of closed pages and idle conversations after saving.
The open conversation, readers, unfinished replies and drafts stay. Choosing a page or conversation
missing from memory starts or joins its read off main. Drawing reads no picture file. A late picture
never replaces a live page, newer rows or a newer place. The window presses held rows
(`HeldConversation`) in the frame of the click, then asks the body what differs, keeping the reader’s
place. It never keeps Trust or the Inbox or draws a file it cannot read.

Unsent words have their own files, apart from the picture: drafts, files, what the user holds, and
messages not known to have gone. Each write is outstanding until it has landed and they land in
order (`HeldLine`), so a message stands on disk before the draft it came from goes, and the window
waits for the line before it goes. While a write is outstanding after a failure the window and HUD
say what could not be saved, with **Save again**. Returning to the app or leaving it for good
also tries the outstanding writes. While waiting, further typing updates the draft in memory
and a newer window picture replaces an older one waiting for the same file.
The window releases a dropped local attachment only after the draft writes have landed.
A write the disk refuses does not hold the window open on quit. One that was on
its way is sent again under its own id and as it was sent, which the body takes once; one to a
contact, or a command, says that it can't tell. A file that is gone keeps its name on the message,
and sending asks for it to be removed or attached again. The words of a place that was still waiting
to be made move to the open conversation; any other place's stay with it, listed or not.

A conversation's picture goes when it is cleared or archived; the body removes the file itself,
whether or not a window is up. Resetting setup removes the picture and leaves the words.

## When the body goes

A body's end is not the window's. The body's last word on the link is `leaving`, which it does not
wait to have answered: `quit` when the user quit, after which the window lands its files and goes,
and `replaced` when whoever ends it opens it again: a relaunch of its own, the updater that said it
will relaunch, the installer whose staged copy stands beside the app. Any other quit, another
program's or the end of the session, is `quit`. No word before the end means it crashed or was
killed. The user's quit in the window is the window's own to finish, and tells the body
(`quitBody`).

A window left standing keeps what the body last said on screen, without what was live
(`FaceFeed.disconnect`): it can be read, scrolled, copied from and typed in. Its link stays closed;
it never joins another body. An act in flight ends with its effects as they are known, one the pipe
had not begun to carry with none, and a new one is answered at once in words. What the user sends
stands in the conversation as sent and waits in the window's words (above): a conversation's message
goes from the next window under its own id, a contact's only when it had not left this window, and a
command is refused. After a second the window says "Restarting…" (`WindowAway`, `AwayLine`). A body
that crashed is opened again from here as soon as the system lists the old one no longer. One that ended before it took this window's
`attach`, twice running, is not; the line says so and has the button.

## One window takes over from another

The next body brings its own window, and there is one way for all of them (`WindowSuccession`). The
windows that stand are the user's own processes running this app's window executable, under the path
a body started them by, with no body left or with this one (`WindowProcess.standing`). With none, a
window opens as it always did. With one, the new window starts as an accessory, laid behind the old
one at its frame, and draws what the disk holds. Once that has been drawn it asks the old one to go:
SIGTERM, which means "land your files and go". The old one lands its picture, draft and unsent
sends, hands on the keyboard and exits; the new one waits for that exit, then reads the unsent
words, takes the Dock icon and, if the old one was in front, the keyboard. Only then does it open
its link, so nothing the body says or asks reaches a window that has not the seat. The body gives
the keyboard back to an old window when macOS brought the body itself forward, and both windows are
the agent's own (`PersonOnlyWindows`) until the old one's process has ended. A window whose link the
body gave up is relieved the same way.

## Asking the window from outside

`handOver` gives a thing, files, pictures and a question from outside the
app; `showWaiting` lands on what waits on
the user as the chat header's capsule does; `replyToBanner` posts a notification's reply as the
user's message with the answer it names in hand, or the notice itself if it names no message.
`handOver` and `replyToBanner` start the window's process without opening its main window.
`summon` opens the HUD's chat or puts it away and answers where it stands; with the HUD off the body asks for the main window instead. A press waits for the one
before, and the body hands over the keyboard only for an opening. A lost link reopens by itself only
when that window had been asked to open.

The body keeps a notification's reply until the conversation holds it (`BannerReplies`) and hands it
again when a window connects. A refused reply stands unsent with its reason. If the conversation
is gone or archived, the body keeps the reply unsent. Only an unaddressed notice starts a chat.
The window releases a refused reply with `letGoReply` after successful resend, removal or a saved
replacement draft. The draft keeps the alert and follows the ordinary send path. A reply this window heard itself stays in
its own preferences until the body has it (`NotificationAnswers`).

## Conversations

The window observes the conversations it shows. The body keeps one watch of the saved file for each,
and ends it, with the rows and reach it remembered, when the last window leaves or the connection
closes. On opening, reconnecting or changing reach, `readConversation` checks the saved file and
answers with each stretch's order, how many rows are missing before it and the rows whose digest the
window doesn't hold. This is the opening read. The window makes no separate request for the whole
transcript. Restoring the selected chat needs its identity in the index. Trust and provider readings
for the composer proceed independently. Only a contact session can require a Dot pull.

`HeldRowMaker` builds the row from the message, its surroundings and its files.
Grants identify files by their own identity so a body change alone does not change the digest.
Step inputs, results and before/after evidence stay in the body. A contact thread uses the
same protocol. `readSittings` returns positions, opening words, dates and selected pictures
without loading a stretch into the window.

`BodyFaceTranscripts+Reading.swift` shows **Waiting** on a row marked `awaitingConsumption`
while the conversation is busy. Otherwise **Stopped partway** requires a cancelled reply
for the receiving run (`receivingRun` when present, else `runId`). A pending approval or
inline card needing attention in the newest stretch sets `waitingForPerson`. With neither,
a complete read gives `false` and a partial read `nil`.

The conversation watch adds open work as the Desk and contacts are read. A step remembers each
title it looked up, including a missing one. Only those titles and the open items for the turns in
view can prompt another look at those links. A mark needs both the turn and the words. The watch
also reads what happened since an answer from changes to the saved conversation and to the sessions
that answer used. The first page can stand before those lines arrive.

The newest stretch is always included. A place absent from the answer and the
row being written comes back as `missing`. On an ordinary revision the window names the last answer
it applied by body life, revision and answer ID. The watch checks the rows of its latest reading,
including file stamps, cards and undo, against that answer's order and digests. A mismatch gets the
full reading. Otherwise only replacements, removed and inserted ranges, changed stretch counts and
changed lines above come back. Removals use old positions, insertions and replacements use new ones.
The window indexes the changed rows and updates their attachment hosts. With no changes only the
answer advances. The notice at `conversation(session)` carries the revision
an answer would now stand at and the row being written; the window asks again when that revision
isn't the one it was last answered with. The Mac HUD keeps its reader as the conversation becomes
ready. The window presses the rows it holds (`HeldPicture.press`), so text size, width, copying,
folding and finding a place ask the body nothing. It asks its press for the rest of the opening page
once that is painted; a reader whose window is not drawn asks at once, since no paint will come.
Restoration requests a stretch around the saved message. The HUD holds reading
positions for the lifetime of the chat pane. Switching conversations preserves the visible line and
its offset while the composer changes with the conversation. Leaving at the end clears the position
so the next visit follows new messages. The HUD keeps its reader while away. Opening the orb
resumes the paragraph. A fresh Small chat opens at the newest turn.

The window asks one question at a time for a conversation: as it is opened, when a notice carries
another revision, for more rows at either end of a stretch and to reach a message or a place in the
talk; what is needed meanwhile waits and is one question. A conversation is asked for and answered
as stretches. `HeldConversation.page` is 64 rows. Scrolling asks for another page at the
near end, a requested place brings a page on either side and Select All asks for the whole. The row being written stays in its last form until
the answer brings the saved one. A question that failed says why over the rows held, with Try again.
The transcript owner remembers the reach of the newest stretch while a window shows the
conversation; the stretches away from it are read as they are asked for.

A width change never reaches the body: the press renders at the room column and the window fits each
user bubble to its own width. A text scale change doesn't either: the window's press restyles the
laid-out viewport first. A paragraph never leaves the process that draws it (`FeedValue`); it
carries its inks by name (`TranscriptLook.Mac.name`), and the window draws each in its own ink of
that name.

Offscreen transcripts are pressed from the rows the window holds, once they are what the body last
said (`QuietCaptureSession`), by a reader of the capture's own that ends with it. They send no
interaction receipts. A conversation that can't be read refuses capture before drawing, with the
cause.

`visibleReplies` names its reader, its conversation and the replies on the screen. Only an actual
draw in a visible, active window reports a painted reply. On the Mac with VoiceOver the painted
set travels separately for first render. A reader's visibility reports go out in order, its leaving
last, and one is told again to a body that has just started. An entry names one message in a
separate report that leaves visibility alone. The body acknowledges a matched receipt after
settlement and returns false while the delivery record is missing. The window keeps outstanding
entries through new arrivals and reconnection.

## Protected windows

`RendererProtection` reports the whole window process's protected windows as one value
(`reportProtectedWindows`), keyed by its connection: one report is on its way at a time, and any
number of moves meanwhile owe one more, read as it goes. Each window comes with what it is in the
HUD, if it is there, and whether a credential is entered in it, which keeps it out of the agent's look at
NativeAgent. A credential's window draws nothing until its own report has been acknowledged (protected
entry). A disconnect releases that connection's
exclusions and no other's. How the agent's pointer and keys pass these windows is the pointer and
the keyboard.

## Files across the link

For a local selection the window sends a bookmark. The body keeps the file once, or keeps the
folder grant locally. The window gets an id with the name, size or item count and a small preview
when available. Drafts and sends carry that id. After the window lands the removal of a draft
reference, the body checks saved drafts and messages before releasing the selection. A selection
that outlives the window is checked again when the body opens.

The window gets a saved file as a read-only `ResourceGrant`, made in the body. A saved attachment's grant
is named by the file's own identity, so every body gives the same file the same name and a changed
file another. A folder or destination the user picked in the window is checked by the body before
its owner saves it. An export names an existing parent directory and one filename, so a new file
needs no bookmark before it exists.

## Pictures of a page

`renderPage` draws a page in the window and the body saves the picture. The body prepares the page's
values through its canonical readers first (`FaceActRouter+Capture.swift`), so a capture needs no
mounted view and starts no observation, then waits for the window to apply that frame. The capture
holds the pane and version it was asked for: a changed selection refuses, a waiting page is drawn
waiting, a Sense page's events do nothing, and web and preview views settle before the picture is
taken (`QuietCaptureSession`). It releases its views and grants however it ends.

# NativeAgent mobile companion

The iPhone and iPad app is a surface of the Mac agent. This page says what it shows and asks for,
how its words reach the Mac, and how phone input and senses reach the agent. How to pair is [its own
page](ios-device-pairing.md).

## What the mobile app exposes

`ChatStore` owns the phone's selected conversation, its drafts and what the user wrote that the Mac
has not taken yet. `ConversationShelf` holds every conversation, so each opens at once, whole, with
no signal. New answers and actions need NativeAgent open on the awake Mac.

The phone is one screen, the conversation, and one drawer. The drawer and its key are on the
leading side. Swipe right to open it, or left when the device language reads right to left.
The drawer holds the table and recent things, the conversations, and the agent with
Settings, with one search under the thumb over all of them that works with no signal. Anything
opened fills the screen from where it stands, and pulling it down puts it back (`PhoneRoom`,
`PhoneThing`). What is open is one stack that a change of size keeps. On an iPad the drawer stays
open, the opened thing stands beside the conversation, and the Mac's shortcuts apply
(`PhoneCommands`); where three do not fit, the drawer steps aside for the opened thing.

The drawer searches visible message text, cards, saved views and attachment names with `FindWords`,
ignoring case and character width while keeping the spelling on screen.
The transcript, search index and opened match use the same rows and drawings. The phone indexes
records as it reads them, including messages saved before the first search. It reads cards that
depend on Inbox afresh on each search. A record that fails to project stays unindexed and the
results say the search is incomplete. Replacing a record clears its index. Older matches continue
by date and record name. A message or file opens over the chat from the sealed record that matched,
leaving the reading place alone. Chat, search and **Recent things** use the same file slot, size
and hash from the sealed message. While the drawer is open, **Recent things** follows changes
to the conversations it shows and keeps the later of the message and opening times.
When a local copy fails that check, the phone drops its entry and continues through the digest
cache and iCloud. The phone marks a file when only its reference is available.

The conversation is a header, a transcript and a box (`ChatView`), and each reads only its own. The
box owns its words, files and queue and is handed to its host once (`HostedEnvironment`), so a page
that lands, a beat of an answer or news of another conversation never draws it again. A page is
observed by its own name, and so is a conversation. Each quoted passage in a reply has the
same character count and one-tap copy as on the Mac.

**Opening is resuming.** The first frame draws the conversation `ConversationShelf` already holds.
The foreground receiver brings iCloud changes to that shelf. Chat follows the Mac's choice of
conversation once the current reply, draft, queued send, open voice line or jump is out of the way.
An explicit choice on the phone stays put.
The phone joins the Mac's evidence and its own by saved answer ID in conversation order.
From the saved bookmark or the first recorded answer, each finished reply advances the place.
The first unread answer gets a quiet line and is where the reader returns. A jump, a reader
partway through a reply and VoiceOver's entry keep their place. Today's activity still appears
between messages. Times describe the interval and place that activity. The lines live only on screen.

A bookmark, link or tap on a held passage opens the page around its saved message by ID.
The live end stays with Talk and outgoing messages. Scrolling at either edge reads the next page
with a page of overlap to hold the visible line. A failed lookup leaves the page in place.
If its anchor disappears, a surviving neighbor holds the page. Only overlapping pages join. **Latest** releases
the older page. Only consecutive records on the reading page can advance the bookmark, even when
a newer reply has been seen. A missing row, a break in the optional predecessor links
(`ZoneMessage.follows`) or live work stops the stretch. A whole line or attachment can retire an
alert. Reaching the final block on an engaged screen adds the conversation and completion to the
phone's drawn receipt. The phone saves the receipt and any advance together, once per change.
Phones 107 and 108 keep sending sightings without completion.

**Send stays put.** The arrow dims as soon as the phone takes the message. A second tap there
does nothing until another draft is ready. Stop appears in its own space between Voice and Send
while there is something to stop. All three keys keep their places. The empty field shares the
row where it fits. On narrow screens, at accessibility text sizes or while the user writes,
the field takes the full row above the keys. At accessibility sizes the field grows with the
room left above the keyboard. When the card and composer need more space, they scroll together.

**What waits** sits above the composer (`WaitingCard`): the Inbox's own rows one at a time with
their answers the full width, one line while the user types, and nothing when nothing waits.
For a Mac-only primary answer, the card names the button on the Mac beside the phone's own choices. A row
answered anywhere leaves by itself; the same row answered twice here is one answer. What the agent
asks of this phone, a place or a photo, stands there the same way. The card in the conversation
shows what was asked and what became of it. At accessibility sizes the question and answers wrap
and the buttons stack. Opening the question from its line or pressing **Next** brings VoiceOver
to the question.

**What the agent made is the thing itself.** A picture, page, sheet, document, chart, board or the
table is one object at two sizes. `MadeFetch` brings a file on a message from the conversation in
iCloud, Mac asleep or not, and asks the Mac for one version of a Make piece (`MadeFileRequest`, at
most 24 MB, a smaller copy named so when it is larger). Each part must match the request and its
byte range. A retry reuses parts only for the same pairing, version, revision and file size.
`MadeShelf` keeps the last 200 MB opened for this pairing out of backups, so recent files open
even with no signal. One thing has one bringing, which goes
on when its screen is closed. A newer file is laid beside the one it follows, so a file being shown
or shared stays. Pictures and movies open on their own stages. Pages and boards draw as themselves.
Plain text (`.txt`) and Markdown open in the document reader with Find and Copy. Other files open
in Quick Look. The share sheet carries that file. In the chat a picture stands at its own size from the first frame
(`MobileTranscriptPreparation`). Pictures sent together fit in rows across the conversation (`TranscriptPictureGrid`).
Tap one to open it on its own.

A press on a movie keeps the time and the copy on screen. A conversation file carries its message,
attachment and digest. A Make delivery carries the version and revision of the file delivered, including
a smaller copy. When the Make original marked from Mac chat matches the full conversation file,
the phone returns through that attachment by digest. The mark stays with that pairing and copy.
Tap the line on the question to return.
Sending a saved question as new to another Mac leaves the mark behind and says so.

In a reply or its full-size sheet, tap a bar or its table cell to inspect the printed value.
**Ask about this** puts that cell above the draft, with its source conversation, message, table,
row and column. VoiceOver offers the same action. A chart in a saved view gives the reading as
drawn at that showing. Inspecting a value leaves the keyboard closed. The phone sends the reading
with the question. The Mac checks the exact cell against the saved or still growing table before
quoting it. If the Mac cannot read the source, the question goes on with that fact in place of the value.

**Read drawing** opens a saved drawing's groups in order with full labels at the user's text size.
Choosing a name leaves the draft alone. **Ask about this** attaches the named mark to that
conversation's draft by message and showing. The Mac checks the mark on that showing at Send.

**The agent is one page** (`AgentPage`): Home, Memories, Personality, Dreams, Capabilities, Helpers,
Connectors, Trust, Providers, the pages it made, and **How I work** with **Knowledge Graph**, **Turn
Inspector**, **Mac Tools** and **Diagnostics**. It follows the Mac's published phone layout when one
has arrived. `SettingsViewFull` holds this phone's own settings and its link to the Mac.

`MobileFacePage` draws the pages the Mac publishes with the shared
renderer. Opening or refreshing Providers on the phone asks the Mac
for [current account usage](SETTINGS.md#mac--control--providers). The phone carries
`openingProviders` with the same dated `pagesAsked` request on each presence update until
the Mac answers. The Mac checks the accounts and refreshes Providers before publishing the
requested pages and acknowledging delivery. Older phones show the latest published reading.
Row actions come by swipe or long press, and a row opens its
linked page. `PhoneReach` says where a link leads on this phone; a row whose link only the Mac can
open is drawn as words. Destructive acts ask first. Every act ticks: lightly when it is given,
firmly when the Mac says it is done, and differently when it is refused.

`PhoneDestinations` holds the one place an alert, a link or the widget opens: a page, a
conversation or an answer in it, a Desk task, a request, an ask for a photo or a place, or an Inbox item. It is saved,
waits for unlock, the pairing and the reading that carries the thing, and is used up on arrival or
with a line that says why it cannot open: already decided, no longer in the Inbox, or from an
earlier pairing. A conversation that could not load offline opens when the connection returns,
unless the user went elsewhere. Before calling an item gone, the phone must reach iCloud, read
the pages and read the relevant snapshot, Inbox for an item or approvals for a request. When the
alert carries a time, the snapshot must be at least that recent.

`MacToolsView` sends Mac notifications, Spotlight searches and output-volume targets
(`PhoneMacControlAction`); the Mac's Trust decides each, Pause, remote access and the action's
category included. Spotlight searches the Mac's home and Applications folders. An incomplete search says it is partial.

[Navigation](WHERE_THINGS_ARE.md#iphone-and-ipad) · [Settings](SETTINGS.md#iphone--settings)

## One conversation, everywhere

The conversation lives in one zone of the user's private iCloud database, `ZoneName.zone(pairing:)`,
and every device holds all of its words. One law: a thing exists once, under one name, one hand
holds the pen, and what a device lacks is what changed after its place.

- **A message is one record** from the press to the end. The phone names it and writes it with its
  files in one save, whole or not at all. Until the Mac takes it the user can change it or take it
  back; that save goes through only if the record is unchanged, so the phone and the Mac cannot both
  win. Taking it hands the pen to the Mac, whose saved row keeps the same identity. Taking is not
  answering: a message that waits its turn stays the user's. What the user typed (`text`) and what
  they shared from another app (`handed`) are two signed fields: the agent gets the second as it
  gets anything pointed at outside the conversation, and only the first can take control. Shared
  text over 16,000 characters goes as a text file, so none of it is cut. While the message waits,
  the note stands on its own and the shared words open from the thing held with it. **Send now**
  keeps the shared text and any held reference separate from the note after expiry. The new
  message uses the phone’s current Chat model, thinking, speed and file access choices.
- **What the Mac holds.** A message is on the Mac's disk, under its own pairing, before the Mac
  takes the pen, and goes from there only when its end is saved. At start each one is compared with
  its record in the zone, and a turn that never began goes back in line.
- **An answer is one record that grows** while a phone is looking, with the line that says what the
  agent is doing. It has the name of the row it will be saved as from its first word, whichever
  device the turn came from, so a file in it opens while it is still being written. The Mac saves it
  0.7 seconds after the last save. The first word and each commitment before a call skip that rest.
  The optional `growing.kept` on the signed row marks a UTF-8 boundary in the redacted stream and
  the spoken position of the words kept. The mark can change alone and stays as later text arrives.
  An older phone ignores it. From an older Mac the reader gets ordinary sentence and final updates.
  Words that only grow go straight from the shelf to the page (`grew`), past the header
  and the box. While the growing line is in sight or followed, the reader spreads the words
  until the next packet is due (`TranscriptArrival`). A picture waits for the words before it.
  Away from that line, under Reduce Motion or when the answer ends, all received words
  stand at once. A drawer or sheet covering the conversation ends pacing. Read receipts,
  the bookmark and alert highlights wait for the uncovered transcript to draw the matching
  version. A growing reply never counts as the finished one.
- **How a turn ended** is written on the message it answers: an error, a stop, a silence, or the
  other turn that read it (**Add to this answer**).
- **A row is what the phone draws** (`PhoneRow`): its words, and for a step what it left changed and
  the link to it. A return carries only the asking
  message's pointer in the existing row face. The phone reads that signed message even outside its
  current window and shows the line only while the message is there.
  A reference the user held carries its visible line and pointer. The sentence the agent
  read, including any local folder path, stays on the Mac with tool inputs and results. Beside each laid row the
  Mac keeps everything it was drawn from, inside the row and outside it (`PhoneSources`: a Desk
  item's title, a card with its grants, a view's last drawing, a file). A row stands while all of
  that reads the same, so opening the app draws nothing. Whoever changes how a row is drawn raises
  `PhoneRow.form`; then each row is drawn once more, the newest first, and only those that came out
  different are written.
- **Every body fits in its record**, at most 700 KB. Words too long for it are kept whole in a file
  under the message, which opens by a tap, and the row keeps their first 64 KB and says so. A step
  whose details would not fit says they are on the Mac.
- **An answer has reached the phone** when its conversation is saved in the zone.
- **A phone's answer to a request** is one record that can only be created, so of two phones the
  first one answers.
- **A file under a message** is named there with its size and hash, and is shown only if it has
  them. The words go first; each file stays owed in the Mac's `ZoneStore` until the zone has it, and
  one that fails holds back no other. A file the message no longer shows leaves the zone; a deleted
  message takes every file of its own along.
- **A saved line that does not read** is not a row. Every other row is laid in its place, and one
  quiet row says part of what was saved there does not read.
- **Everything the Mac forgets or deletes** leaves the phone by the same read. The Mac takes out
  only what it laid itself, and only after the whole conversation came from one reading.

`PhoneHand` reads. While the app is open it asks whether anything came after its place every 0.75
seconds while something is being answered and every 3 seconds otherwise; a push covers the time the
app is closed. Each page of changes and the new place are saved together in `ZoneStore`, one SQLite
file in the app group. An alert brings the conversation with it: the notification extension runs the
same read before the alert appears.

**The newest first.** iCloud gives changes in the order they were made, so the end of our
conversation comes last. The Mac writes `newest`, one record that names the conversation's last 80
rows (`ZoneHand+Newest`). When a page says more is coming, the phone fetches that record and those
rows by name before the page is shown. What is read by name never moves the place, so nothing in
between is skipped, and a phone closed halfway goes on from the last page it saved with the newest
rows already in the room.

**Reading always works.** Each body reads its own fields one by one: one that is missing or of
another shape is left empty and the rest stands. A row stands as long as it has words or an author.
A record whose seal does not hold, or whose body is no JSON at all, is passed. A page that could not
be fetched is no page: the place does not move and the next read asks for the same one.

**What a phone keeps is light.** A step's input and result words leave each row as it is read, and
the digest of the words as they were sealed stays, so its signature still proves it.

**Two processes, one place.** `ZoneStore.keep(_:from:)` compares the place it started from and
writes the page and the next place inside one transaction. The one that comes second finds the place
moved, writes nothing and reads on from there.

The Mac's transcript is the truth. The Mac reads the zone first and makes one only when it is
missing; then everything is laid again. A device whose place is too old reads from the start. What
the user wrote that the Mac has not taken stays on the phone and goes again under its own name. A
zone of an earlier pairing goes once the Mac has just made sure that it is not the current one.

**No zone, nothing said another way.** The phone keeps the message and rereads the pairing key.
For a paired phone, `PairedMacClient` gives Chat, the header and **Settings → Connection** the same
next step. If iCloud can’t find the conversation, open NativeAgent 0.6.31 on the awake, online Mac.
**Get the Mac update** opens the public Mac release page. The header and Connection also let the
user share that link. A known iCloud sign-in or storage problem takes priority. Reading the current
pairing key clears the sign-in wait. A successful conversation read for this pairing clears the
missing-conversation hint and releases the original send. Silence
alone says nothing about compatibility. The Mac lays the zone as soon as it holds
the pairing ([each state of a pairing](ios-device-pairing.md#the-key-names-the-place)).

Each record carries when it was pressed, saved, taken, answered and finished, and the phone returns
when the end of the answer was on screen. **Diagnostics** lists the last eight messages.

### A message on its way

`OutgoingSend` keeps what the user wrote until the Mac has it: `waiting` is not in iCloud, `leaving`
may be, `accepted` is there, `taken` is the Mac's. `ChatStore+Steps` makes one change at a time to
one message, and the user's wish, to take it back, send it now or send it again, stays on it until
iCloud has confirmed it. `UserPen` is the one way the user's message is written into the zone, for
the app and the share sheet.

`ChatHeld` is the one saved record of that, `chat/held.json`: messages, unsent speech, drafts,
shares taken in and the last 64 identities of messages let go. `ChatHeldFile` writes all of it
together, so a draft, spoken words, a notification reply or a shared file is let go only once the
message that takes it over is saved.

- **Shown at once.** The message appears at the press. During a connection break the next step
  stays with the message holding up delivery, even when the user sends another.
  Only a successful local save or a restored message with its files can say it was kept.
  Files show upload progress.
- **It outlives the lock.** A send holds background time, and iCloud finishes the upload even if iOS
  stops the app.
- **Drafts.** What is typed and attached is saved as it changes, by pairing and conversation. The
  composer remembers the draft at the tap, before permission, selection or preparation. Photos,
  Camera, Files, keyboard Attach, pasted text and **Ask about this** stay with that draft even
  when another chat opens. A first draft follows its first conversation. If Send or Talk has
  taken the draft or the pairing changed, a late choice goes nowhere and the phone says why.
  The composer clears when the message is taken. If it cannot be saved, the words and files come back.
- **Which conversation.** Ours is the one the Mac names in the zone. Until the phone has read that,
  a message stands in the room without a conversation, saved and waiting, and says so. When it is
  known the message goes into it, whatever else is open. The phone begins a conversation only for
  **New chat**, or when the Mac has said that none exists: an index read whole, with no conversation
  of ours and every count an explicit zero. Anything not said is not known, and begins nothing.
- **Order.** One conversation's messages leave in the order they were pressed; other conversations
  do not wait. A message written while an answer runs waits above the composer. **Add to this answer**
  sends the words now. With a file or a subject in hand the button reads **Send now**. A question
  with a subject in hand gets its own answer, including when spoken. Other messages can join the
  running turn under the [arrival rules](ANATOMY_OF_A_TURN.md#an-arrival-joins-a-running-turn).
  The user can also remove a waiting message.
- **Once.** The exact envelope is saved as `leaving` before the save to iCloud starts. When iCloud
  did not say, the message is looked for by its name after a whole read, and goes again under that
  name only if it is not there. A lost connection or an unconfirmed save leaves delivery uncertain
  until that read. The phone says so without claiming the message failed.
- **Why it stopped** (`OutgoingStop`). A saved message waits for a restored path or contact with
  iCloud. If iCloud gave a retry date the message remembers both the date and any earlier recovery,
  and goes when both allow it. A successful iCloud write clears the storage warning in Connection.
  The affected message keeps its reason and **Retry send**. A full disk or iCloud storage,
  content that cannot go and a refusal wait for a tap. A Stop by the user ends only by the user: it
  takes back what the Mac has not taken, and a message the Mac took first gets the ordinary Stop for
  that run.
- **Taken back.** While the conversation is unavailable, Stop stays on the original message.
  The phone keeps its ID until iCloud confirms the withdrawal or the Mac takes the message.
  A withdrawal marks the record, creating it if the save may still be on its way. The Mac clears
  the mark. Sending again after a confirmed withdrawal starts a new message.
- **Bytes once.** `OutgoingAttachments` keeps one protected file per attachment; messages and drafts
  name it and the last one lets it go.
- **A change of Mac.** Messages the old Mac had not taken, the words in the composer and unfinished
  text on pages stay marked **Saved from an earlier pairing**, to copy or to send to this Mac as
  new. If the conversation or pairing changes while the phone reads those files for a new send,
  the message stays unsent. The pages and the board start clean.

## The voice key

`VoiceKey` is the composer's one way to speak, and `VoiceLine` is what it opens.

- **Hold** says one thing: letting go sends it.
- **Tap** keeps the line open. Words go at each pause, the answers are spoken, and the next tap
  finishes talking. A press shorter than 0.35 seconds is a tap, and the sound already in it counts.
- **Slide away**, past 70 points, cancels: nothing is sent.

VoiceOver offers the tap. Talking in Chat needs no Live Activity. The haptic means live
capture, and `VoiceSound` keeps up to two minutes of sound until the recognizer is ready for it;
what cannot be kept is said. The first press asks for the microphone and speech once and keeps the
line open for the words that follow; a refusal says so and links to Settings. The line reads
`SpeechListener`, the one on-device recognizer the phone and the Mac share; the first use of a
language downloads it, and the line says so. Only words are sent, with what recognition was unsure
of, and no recording is kept. Chat keeps the text shown in the field as it changes. While the
keyboard marks a candidate, Return belongs to the keyboard. Send and Talk in Chat take the
visible words, files and what the user holds at the press. **Reply** holds a whole saved answer.
**Reply to selection** holds the visible words within one answer, including across paragraphs,
with both block offsets. The Mac checks those words in that saved answer before quoting them.
If the passage changed, the agent says so and quotes nothing. Tables and attachments keep their
own actions. The first spoken message goes through Send with the typed words first. The box is
free for the next message. A cancelled or wordless press gives the draft back. If the box now holds
a different reference, the earlier draft stays separately
editable above the box, including after reopening the app. Talk from outside Chat, including the
Action button and widget, takes speech alone.

Every press on the key, the keyboard, the Action button or a control comes through `VoiceLine`.
While the microphone is open, another press finishes talking. Lifting a finger ends only the press
it began. A press with no pairing opens pairing and says so.

A press holds its conversation and pairing from its start. Recognised words are saved as unsent
under one identity and become the outgoing message in one step. If either has changed by then,
they stay unsent where they were spoken.

**The sounds on an open line.** A soft tick says the microphone, conversation and recognizer are
ready together. The usual send tick means the iPhone saved the words. A higher tick answers it
when the signed record shows the Mac took the open question or confirmed its join. If the answer
is already coming, it takes precedence. A lower tick gives the floor back only once the answer
has ended and its last playable phrase has finished. A pause while more words can arrive stays
quiet. A deliberate silence gets the same ending tick. A written-only answer gets “That’s in Chat.”
When the agent is waiting, Talk says “I’m waiting. Check Chat.” A hold keeps just the send tick
and the spoken reply.

The Live Activity and sounds follow the same question through delivery and playback. The activity
shows when the Mac reports sleep, restart or closure while an answer is pending. Chat and Talk
distinguish a rejected send from one that might have arrived. A lost connection, a block, a failed
answer or a place that cannot be checked gets a short explanation. Details stay in Chat. An ending
that arrives during noise waits for recognition. If there are no words, the ending plays before any
connection warning that still applies. New words replace the question and its pending sound. Local sounds use
the same audio route as the answer and yield to speech. They leave no message, reading mark
or answer timing. The ending tick says only that the answer ended.

An open line does not change the screen: the words appear in the conversation as they are heard, and
cards stay answerable. Any sound pauses the spoken answer at once. If recognition finds no words in
it or fails after release, the answer resumes at the interrupted phrase once the last take settles
and the line is still active. As soon as words settle, only the newest spoken
question can take the voice, even if earlier answers have yet to arrive. Earlier work stays in Chat.
When the question joins a running turn, the Mac marks the end of the prose kept before the join,
including the growing sentence. The phone follows that turn from the next phrase, even if the first
update it sees includes the finished answer. On reconnect, Talk follows the question and the turn
that took it by ID even when both have left the live page. If the place is unknown, the phone says why it stopped.

**Where the voice stopped.** Once playback starts, a cut records the answer and the last phrase
played through (`HeardTo`). The latest cut goes once with the user's next words in that conversation,
spoken or typed, unless the phone finishes reading that answer first. The agent sees one line above
the words. The saved user row keeps the cut and the conversation shows it quietly in the answer.
The Mac also reports cuts to answers read aloud there. Playback tells where the voice reached.
Only the user knows how much they heard.

A call, Siri, unplugged headphones, a change of conversation or pairing, or the app leaving the
front during a hold all end the line in one way: what was said is kept above the composer as an
unsent message with the reason, to edit, send or discard. On iOS 27 an open line that the system
interrupted opens again by itself when the system recommends it, in the same conversation and only
if the user has not spoken or closed it since. On the next audible opening in the same place
the agent mentions an interrupted line without reading the unsent words.

**An answer that will be heard.** The phone marks a message whose answer it will speak with
`answerHeard`, and the Mac marks words spoken there when that Mac will read the answer aloud.
`Turn.answerIsHeard` carries it into the turn's current facts, and the agent shapes the answer for
the ear. The opening is one short sentence with the useful answer or the one assumption the user
might correct before work begins. Otherwise work starts silently. Details stay in Chat.
Quiet mode or a missing phone voice leaves the phone message unmarked. Telegram answers in
writing, so a voice note there is unmarked.

`TalkPlayback`, shared with the Mac, speaks each answer a sentence at a time. Once the agent
commits words before a call, both readers check the rendered phrases through that place and release
the last sentence too. Later text in the same update still grows separately. A final answer can
arrive first or complete the same reading. A change to words already queued, or a failed reply,
silences the reading at once and shows the reason. The voice is the one
the Mac's `VoicePreference` names, at the best quality this phone has of it; without it the answers
stay in the conversation and the line says why, and it never picks another voice. Download a voice
in **Settings → Accessibility → Read & Speak → Voices**, or select an installed one on the Mac and
sync again. Ask the agent to turn on **Quiet mode** to suppress speech and the voice cues while keeping
listening available. A change requests a snapshot for a phone in use and stops playback on receipt.

After the last words the line keeps its audio route through a connection break while the saved
message waits. A block needing the user, Stop, Quiet or the end of background time releases the wait.
A reconnect never opens the microphone or revives a closed line.

**From the Action button, Control Center or the Lock Screen**, `VoicePressIntent` requires a Live
Activity even if the app is in front. On a locked phone iOS asks for Face ID or the passcode first.
If the activity cannot start, the agent says why and the microphone stays closed. If iOS requires
the app in front for the microphone, the same press can continue there. The activity says **Opening**
until capture starts. The clock counts from that take's start. No spoken words appear on the activity.
If the activity disappears, recording from that outside press stops and any recognized words still
unsent stay in Chat with the reason.

Finishing on the activity or pressing the control again closes the microphone. The same activity
stays through the spoken answer and goes away when the answer ends. **Stop speaking** silences the
voice and leaves the reply in Chat. Each button acts only on the take and operation it showed.
The activity renews each minute. After two minutes without an update it asks the user to check the app.

`TalkTimings` keeps the elapsed times of the last 20 spoken messages in memory, with no words or
audio, and **Diagnostics** shows them. Once nothing more of a message can be timed, its times go
with the device's own record and the Mac writes each once to its turn trace as `phone.talk`.
[Spoken timing](ANATOMY_OF_A_TURN.md#spoken-timing) includes the phone's save before sending.
The Mac receipt interval ends when the phone learns of pickup. While the line is open that record also
names the conversation spoken in, and the Mac holds [a turn's
opening](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel) as it does for a
composer.

With **Speak chat replies** on, Chat reads completed replies to typed messages aloud in order.
An answer that arrives during another reading waits its turn. When Chat has no reading for a
completed reply, VoiceOver announces its arrival in the open chat. The open voice line has its own
spoken answers unless Quiet mode is on; a message sent by voice stays text-only in Chat after its
line closes. **Chat actions** and VoiceOver offer **Copy last reply**
for a saved answer. Copy uses the transcript's visible words, leaving closed folds out.
With spoken replies enabled, the voice line closed and quiet mode off, **Read last reply aloud**
plays that answer on request. The transcript's VoiceOver actions also offer each visible saved
text reply in order. Talk and Chat use one phrase queue. **Stop reading** clears it, even during
preparation. Changing conversations or leaving the pairing stops playback. **Continue reading**
beside **Read aloud** restarts the interrupted phrase when the pairing, conversation, answer and
spoken words through that phrase still match. Reading the whole reply to the end clears its place.
Finishing an excerpt or reading another reply leaves it available. The phone keeps these places
locally with the saved messages.

## What the agent is working on

`PhoneTurnActivity` uses the Mac's time for taking the message, writing the growing answer or
reporting on that run. After five minutes (`MobileWorkActivity.holds`) without news of that work,
the light stops and Chat says **Last heard from your Mac at** that time. The partial answer stays.
Loss of contact takes precedence. A turn elsewhere with a dated work record ages the same way.
**Stop** on that line names only the run shown when the user tapped. The phone asks about
earlier turns together and each settles by itself; one the Mac cannot read says why and is asked
again when the app next opens.

While the agent works, the phone shows the turn's one presentation, the `TurnPresentationState`
Telegram's card renders: its `presenceLine` rides on the growing answer. It says the Mac heard the
message, then that the agent is thinking, names the running step ("Opening Calendar") or the call being written, and puts "Waiting on
you" first once a step filed an approval. Once the reply starts, the line clears. A wait between
steps still shows its reason, including a plan reset when known, until the agent continues.

The number on the app icon changes only by a count the Mac confirmed, zero included, or a change of
Mac. A reading that is missing or incomplete leaves it.

## One glance

`PhoneGlanceWidget` is one widget for the Home Screen, the Lock Screen and StandBy. It shows the one
thing for the user now: a question until it is answered, then a promise come due or a result they
asked for that they [don't know yet](EXPERIENCE.md#known), or the agent at rest. It says how old
that is, and at rest when the Mac was last heard. It shows the kind of thing, never the words,
locked or not. A tap opens the thing itself. Inbox-only notes and those grouped on return
stay out of the widget, even when a note links to a conversation.

The Mac chooses it, in one small thing it writes over in the zone, `now` (`ZoneNow`, laid by
`ZoneHand+Now`): the kind of thing that waits, where it is and since when, never its words. A change
in what waits rings, so the widget is right though no page was sent. The same record carries
the Mac’s name when available and optional reading evidence by conversation and saved answer ID.
Changes to these alone stay silent. The phone reads the name only from the signed record for the
current pairing and shows it in [Connection](ios-device-pairing.md#move-to-another-mac). An ask this phone holds
(`PhoneRequests`) comes before it. `PhoneGlanceFacts` writes `PhoneGlance` to the App Group when
that changes; while a reading is missing the last one stands. It carries the pairing it came from,
and a new pairing or removal clears it.

## Where the user is

**Settings → Places** lets the user save a place and enable reports of arrival and departure.
`PhonePlaces` keeps the saved place on the phone and publishes an enabled place's name and
transition, never its coordinates. Monitoring needs Always location access.

**Settings → Phone senses** exposes individually opted-in readings, which `PhoneSenses` sets up and
gives to the paired Mac.

**Senses are a state.** The newest reading of each stands in the phone's own record in the zone
(`ZoneDevice.senses`), written over in one save once a wake's readings are in: no letter, no
receipt, nothing to clear. Beside them stand the beginnings of today's movements, sixteen at most
and the first among them, because the next movement would hide the morning's first. The Mac keeps
what it had not read before (`iCloudBridge+Senses`). Arriving and leaving are events and stay
letters; the Mac taking one out of the zone is its receipt.

The phone reads its senses when it opens, when the user sends from it, when iOS wakes it for a saved
place or a move of about 500 m, and when something there rings it. Nothing wakes it only to read
again, so a reading can be hours old. Its row on the Mac says **Last I heard** and when.

| Reading | What it reads |
| --- | --- |
| Motion | Activity estimate and confidence; when it began, or that it was already under way 15 minutes earlier |
| Focus | Whether Focus is on |
| Sleep clues | Charging and phone-local night |
| Battery | Battery percentage |
| Headphones | Audio-route category |
| Connection | Network type |
| Apple Music | Playback state and available title and artist |
| Photos today | A count of visible photos dated today, marked partial with Limited Access |
| Location | Last known latitude, longitude and accuracy as reported by the phone for the paired Mac to read, and where a photo the user chooses was taken, which goes with the photo |

A turn sent from the phone carries each enabled reading less than 15 minutes old, except Location,
to the selected AI provider. Presence on the Mac reads the same fresh ones, and a change can come to
the agent between turns. The agent can look up the kept ones, [64 events in all](data-bounds.md),
and the last location. The switches say so. Turning a sense off retires what of it was still to be
sent; accepted records follow the owning store's bounds. The guide shows **last changed** and **last
checked** apart, and a check never renews the age of a reading. [Setup metadata and
privacy](../PRIVACY.md#icloud-and-phone-data)

Three kinds of phone evidence stay apart.

- **A phone turn** says the user sent it from the phone, never that the user is on the phone now.
- **NativeAgent being open on the phone** is concluded only from the signed foreground presence the
  phone writes while the app is active or a voice line is open, 0 to 60 seconds old by this Mac's
  clock; a pairing change forgets it, and other signed phone messages renew contact but not that.
- **A reading or a place transition** is current only within 15 minutes; after it, it is dated
  history.

`PersonPresence` combines Mac input with `PhoneSenseHistory`. Fresh movement can establish departure
when it follows known physical Mac input; when that input time is unknown, phone motion remains an
observation. Physical Mac input can establish return. The phone's silence leaves phone evidence
unknown. Charging at phone-local night and fresh, sufficiently confident stationary motion can
support a tentative sleep reading when the Mac has no current evidence that the user is there.

### What the agent asks of the phone

`app` action `phone.request` asks the user on the paired phone for `location.current`, `photo.pick`
or `photo.capture`, with `why` in the agent's own words. The phone owns the permission prompt. The
ask sits above the composer with a yes and a no, and its alert opens straight to the camera, the
photos or the yes. It waits until the user answers it or the agent withdraws it (`kind: withdraw`,
`request_id`); it does not expire. With alerts off or in quiet hours it waits in the app without
one, and the action says so. A failure on the phone keeps the ask and says why. The ask needs a held
pairing, not the app in front. `wait_seconds` (1–120, a longer one taken as 120, default 60) is only how long the call stays
for an answer while the phone is open; after it the action returns `waiting` with the request ID.

A chosen photo keeps the capture time supplied by Photos and, with the Location sense on, the
place supplied with it. The phone sends a JPEG up to 1,280 pixels on its longer side and 450,000
bytes. A photo that exceeds the byte limit leaves the ask open for another choice.

The Mac keeps one `phone.request` row per ID in `Asked` before sending. It holds the pairing,
devices, asking turn and conversation, peer sources and file access. Trace retention has no bearing
on delivery. `ZoneHand` keeps the signed letter until pickup, and a withdrawal until the addressed
phones have taken it. The phone signs the names of the letters it has saved in its device record.
An answer also proves pickup. A withdrawal received first closes that ID on the phone. Removing a
phone ends its part in outstanding requests. The first answer already on its way when an ask was
withdrawn can still arrive.

`MacPhoneRequestChannel` waits separately for each ID. Before releasing a waiter, the Mac saves the
answer and keeps a checked photo at `generated/phone/<id>.jpg`. The active call can show the photo
in that turn. After the wait, a `returned` happening on the `phone` door brings the answer back to
the asking conversation, including the coordinates and time of a location reading or the path of
a photo. The return carries the saved photo as an attachment. Both paths honor Image understanding
and the model's image limits. A peer-steered or unattributed ask records its return without opening
a thought. An answer with no known request records only its status as a world event.

`phone.location` waits 90 seconds by default. Phone settings need one paired, open phone. One read
returns the control and its value. A change names the signed open session and the value read there.
The phone checks both at the change, including after a consent sheet or a queued write, and returns
the previous and actual rows together. A late request for an ended session gets an explicit answer.
Companion builds 107 and 108 still use the expiry field, report only the resulting row and send no
pickup list. Their changes have no on-device comparison or session check. For those builds the Mac
uses the signed read as the previous row and keeps an unacknowledged withdrawal.

`setting.get {setting:"phone.settings"}` returns the phone's own directory, and its ids reach the
same owners as the phone's own controls ([Settings](USER_GUIDE.md#settings)). It shares the **iPhone
Notifications → Write** switch in **Trust → Apps and features** with `phone.request`; off blocks
reads and changes even under Full Mac. Enabling a sense or a saved place's reports asks on the
phone; appearance and turning things off do not. Reading includes disabled saved place names and
switches, never their coordinates. A new place, deleting one and pairing stay with the phone.

## Transport architecture

`CloudKitDeviceTransport` uses the user's private database. `BridgeMessage` carries signed messages
and letters. `ChatAttachmentTypeResolver` supplies the 10 MB per-file limit for the phone picker
and the Share extension. Both take any file. When only part of a selection opens in Chat, the draft keeps what
opened and one notice identifies the missing files or photos and why. A folder attached on the Mac has a name and id on the
phone. Pointing to it uses that id on the Mac. Its grant and contents stay there. [Sharing](ios-sharing.md) · [Pairing and signatures](ios-device-pairing.md#approval-authority)

On the Mac, `ZoneHand` is the one hand on the zone. It lays the transcripts, the list of
conversations and the files into it, writes only what changed, and lays nothing until a phone is
paired or has written its own record there, so a Mac without one keeps its conversations to itself.
It takes a phone's message once its turn can begin. `ICloudIncomingTurnForwarder` routes it into the
Mac body, where the same turn owners serve the other chat surfaces. `PhoneArrivalOrder` starts one
conversation's messages in the order they were pressed. Admission releases the next eligible
send at registration, so a third message can join before the second has its receipt. Each run
keeps its own [Stop](STOP.md#stop-the-identified-run). The bell wakes the reader, which rests a second
while a phone is looking and 20 seconds otherwise (`NAMacPresence.receiveInterval`).

Every body in the zone is signed with the pairing's key (`ZoneThing.sealed(with:)`), and a thing
that does not verify is not read. What the Mac and the phone tell each other beside the conversation
(requests to pair and the answer to them, actions and their responses, alerts, asks, arriving and
leaving) goes as a letter in the same zone (`ZoneLetter`). Ordinary Mac letters age out after a week.
Phone requests and withdrawals stay until taken as described above. A letter too long for
its record has its message whole in a file beside it. A letter goes again under the same name, so it
is never there twice, and it counts as handled only once its work is saved. One that does not prove
itself is passed; one that could not be fetched, or whose work here could not be saved, is tried
again at the next read.

**One bell.** Each save that concerns someone at the other device also writes one small record in
the zone, `bell`, and the zone's one subscription is to that record's type. It rings for an ending,
a letter, a change of what waits for the user, and a phone that starts to look or asks for the
pages. Words that grow, other conversations, pages and sense readings never ring. A lost ring costs time only: the other device reads after its place
anyway.

**What stays outside the zone**, in the database's default one: the pairing record, because the key
in it is how a device finds the zone; the Mac's presence, which a phone reads before it holds a
zone; the snapshots' status records, which are one current state each and which no subscription
watches, so one sent wakes no phone; and the alert record, because iOS shows an alert only from its own
subscription.

**As long as iCloud asks.** An error from iCloud carries the wait it asked for
(`DeviceSyncError.transient(message:retryAfter:)`), and every loop on both devices rests for exactly
that.

**Who is looking.** `ZoneDevice` is each phone's or iPad's own record: its name, whether it is
looking, its signed presence with the conversation in front there, the conversation spoken in, its
last talks' times, the newest reading of each sense and the pages it asks for once (`pagesAsked`),
so two devices never overwrite each other's. `NAPhoneForegroundPresence` sets
its 30-second beat. `PhonesLooking` on the Mac holds one fact per device: a phone is looking from
its word that it is, until its word that it left, its removal, or a minute on this Mac without a
word. Opening the app says it first, and a message sent from the app carries the same word in its
own save, so the Mac's reader is quick from the first press; the share sheet's messages do not carry
it. Everything on the Mac that depends on a phone looking asks this fact. It holds a ring for the
conversation in front there and proves nothing seen ([known](EXPERIENCE.md#known)).

**When the Mac was last heard.** The Mac publishes its presence at launch, when the app comes
forward or goes back, on wake, when the network returns and when a conversation's turn ends, and at
the latest 240 seconds after the last beat (`NAMacPresence.beat`). The phone counts it as in contact
for 300 seconds (`phoneWindow`), so a missed beat leaves a minute, and after that calls it waiting.
**Settings → Connection** dates it as **Mac last seen**. Silence never says the Mac stopped and
never settles a send, and how old a page is says nothing about the connection.
A presence write replaced before sending counts as skipped. A failed write carries the redacted
cause into the loop result and the connection repair report.

**When the Mac leaves.** Before it sleeps, closes or restarts, the Mac puts one signed word in that same
presence record (`NAMacPresence.Word`: `here`, `asleep`, `restarting`, `closed`), and sleep waits for it, about ten seconds at the most
(`MacSleep`). The header’s connection details and **Settings → Connection** show the last signed
departure separately from what to do next. Newer Mac contact supersedes it. When opening the
shared store or catching up with the notification extension, the phone checks the newest verified
Mac record there. Both presence and conversation records carry iCloud’s save
date. A successful read alone says nothing about whether the Mac is awake. A finished answer
gets no wait.

The Mac records a signed Stop through `ChatCancelFlag`, including when it arrives before the message
it stops. [Turn anatomy](ANATOMY_OF_A_TURN.md) · [Delivery and
face](EXPERIENCE.md#delivery-and-face)

## Remote actions and snapshots

**Pages go when a phone looks.** The conversation's own rows, answers and files go to iCloud at
once, whether or not anyone looks: that is what makes opening the phone instant. The agent's pages
lie in the same zone, each as its own thing (`ZoneHand+Pages`), and `MacSyncEngine` publishes the
rest of what the phone shows as Mac-owned snapshots, in groups (`NAMobileSnapshotGroup`). Both are
built and sent while a phone looks (`PhonesLooking.isAny`). With nobody looking neither builds
anything. The moment a phone starts looking the Mac reads everything again and sends what changed.
The phone shows what it holds first and the fresh ones as they come, never a blank. A page comes
with the phone's own read of the zone; `now.pages` says when the last snapshots went, and the phone
in front reads them when that moves.

Two things build pages with nobody looking. A phone asked from its lock screen or by Siri for what
only a page tells, the open requests, asks for the pages once and waits for them; the Mac's
`now.answered` says they went. And the Doctor's repair rebuilds them. What the user must see or
answer needs no page: it rings as `now`, an alert or a letter.

- **One writer.** A pass holds the writer through publication; what changes meanwhile is one pass
  after. A payload equal to the one published is not written, sent or dated again: a snapshot's time
  is when its content last changed, and approvals, Inbox and memory proposals carry a `revision`
  that only rises.
- **A failed read is never an empty page.** It names its source in the phone's read health, and the
  last accepted data stays, marked as not updated. The files the Mac laid are checked against their
  digests at startup and when they change, and a damaged one is rebuilt.
- **A page arrives alone.** A page is one `ZonePage`: its id and its shared `PartFaceSnapshot`,
  packed. The Mac remembers the `pageRevision` it last sent of each and writes a page only when that
  moved; the owner's epoch does not travel and moves nothing. The phone holds each page as its own
  watched object (`PhonePages`), opens one off the main thread only when its seal is new, and only
  what draws that page draws again. One that does not read shows its own failure while the others
  stand. A page leaves the phone only when the Mac takes it out, which waits until the agent's own
  pages have been read. No page rings.
- **What fits.** A page's body is at most 700 KiB packed and 8 MiB open. The Desk goes without its
  table's drawing before it goes over; any other page over that is replaced, alone, by an unavailable
  one (`face_budget_exceeded`) that says why and where to read it. A group's record is at most
  800 KiB compressed and 8 MiB open; one over that fails and says so, and no file is dropped to make
  it fit.
- **Pages stay readable by older phones.** The forms only grow (additive
  forever). A block kind a phone does not know shows **Update
  NativeAgent on this iPhone to see this.** and keeps the rest of the page.
- **A new pairing brings its own pages.** Losing the pairing clears the ones on screen, and a
  missing delivery never brings an earlier pairing's back.

**Acts.** `iCloudSyncEngine` signs and sends what the user does on a page, and `MacSyncActionRouter`
checks the phone's authority before it calls the body owner. A Face submission carries its row's
drawn call and runs while the row still offers that call, a form with its own `formRevision`; a row
that no longer offers it returns `stale_row` and nothing changes. The phone verifies the signed
response against the original message, transaction and action. `outcome_unknown` leaves the
execution unconfirmed: follow the original transaction and check the Mac before repeating a
consequential action. The automatic phone announcement keeps the same transaction record without
asking the user to retry it. Protected credentials are entered on the Mac. [Action
protocol](approval-schema.md)

A document or page beyond its projection is read by the row's signed `faceRead`, in chunks checked
against the request's identity, cursor and revision. **Cancel waiting** ends the phone's wait and
leaves the sent read with the Mac.

**The table on the phone** is the Desk page's drawing in the shared interactive canvas. Touch and
Pencil move, resize, draw and place elements; VoiceOver and a hardware keyboard follow the same
frames. Each edit sends an element's id and the changed fields, and the words it was opened with:
the Table writer refuses one whose words have moved on, and the phone keeps the draft. **Resume
waiting** checks the original request, and after an unknown outcome **Check table** compares the
change with that element in the committed drawing; other elements stay editable. A table slice on a
page opens the table fitted to its elements, and **Show all** returns to the whole table. When the
drawing is unavailable the Desk stays, and says so.

Refresh on the phone reads the zone to its end for the pages and rereads the snapshots it received;
it does not ask the Mac to publish. For a damaged
projection, ask the agent on the Mac to run
`app {"action":"doctor.repair","args":{"check_id":"icloud_bridge_state"}}`, which rebuilds and
republishes the phone's pages; only a later healthy reading proves recovery.

### A conversation with another agent

`MobileAgentThreadView` shows a contact's thread with each sent message's standing under it, in the
Mac's words ([what became of a message](agent-communication.md#what-became-of-a-message)). The
agents list carries each contact's newest state; a thread is read alone, when it is opened or its
contact's state moves.

`send_agent_message` carries the message's own `message_id`. The Mac answers about that send:
`accepted`, its `exchange` and its `standing`, with the refreshed `thread` when it can be read,
otherwise `refresh_failed` with why; the message is still sent. The Mac sends one `message_id` once
and answers a repeat with what it already knows; when its records cannot be read it sends nothing
and says so. **Check** asks `get_agent_thread` about the `message_id` and never sends;
`message_known` is `true`, `false`, or `unsure`. When nothing can say whether a message left, its
words stay in the form.

Every contact summary and thread carries the Mac's rising `revision`, and the phone takes a reading
only when it is not older than the newest it has taken for that contact.

## Notifications

The Mac decides every alert: what is owed to the user and which door rings is [the experience
record's](EXPERIENCE.md#known); how the phone shows it, what it proves and when it leaves is in
[phone alerts](apns-push.md); what a press does is in [Siri and notification
actions](siri-notification-actions.md#iphone-and-ipad). The phone makes no approval or Desk alert of
its own.

Under What changed, a finished Make choice opens the version the project chose. The phone
sends the visible row’s revision key in a signed `KnownWord` on a press or when the reader leaves.
The Mac matches the key to the current Desk close and chosen version even before Today loads.
An earlier phone can open the link without sending that receipt.

The phone silences an alert for the conversation in front or for the exact ask showing above
the composer. A drawer or page covering Chat lets the alert through. Other alerts stay audible
as allowed by the user's notification settings.

Mac and phone toasts share `SystemToastCenter`, each with its own queue. A toast replaced under the
same id starts its time again.

## Source map

| Area | Owner |
|---|---|
| Shared transport and wire format | `DeviceSync/` in NativeAgentShared: `CloudKitDeviceTransport`, `BridgeMessage`, `DeviceCloudKitPreflight` |
| The conversation's zone | `DeviceSync/Zone/` in NativeAgentShared (names, sealed things, the store, the reads and `UserPen`); `BodyRuntime/PhoneSync/Zone/` on the Mac; `Sources/Sync/Conversation/` on the phone; `NotificationSupport/ConversationHold.swift` for both phone processes |
| Mac pairing, snapshots, actions and letters | `Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/`, the letters in its `iCloud/` |
| The phone's side of the link | `iOS/NativeAgentMobile/Sources/Sync/iCloud/`; pages and actions in `Sources/Sync/iCloudSyncEngine+*.swift` |
| Phone chat | `iOS/NativeAgentMobile/Sources/Chat/`; its screen and drawer in `Sources/Room/` |
| Attach menu and picture preparation | `MobileAttachmentMenu.swift`, `PhoneCamera.swift`; `MobileChatAttachmentPreparation.swift` sizes a picture for Chat or the photo request and keeps when it was taken (`PictureTaken`), and where only while the Location sense is on; a picture chosen in Files keeps its own size and bytes, with only the place taken out |
| Voice | `iOS/NativeAgentMobile/Sources/Voice/`; `ControlSupport/VoicePressIntent.swift`; `LiveActivity/PhoneVoiceWidget.swift`; `Speech/` in NativeAgentShared, which the Mac uses too |
| One glance | `ControlSupport/PhoneGlance.swift`, `Controls/PhoneGlanceWidget.swift`, `Sources/TurnActivity/PhoneGlanceFacts.swift` |
| Phone senses and presence | `iOS/NativeAgentMobile/Sources/PhoneSenses/`; on the Mac `PhoneSensesGuide.swift`, `PersonPresence.swift`, `PhoneSenseHistory.swift`, `PhonePlaceHistory.swift` |

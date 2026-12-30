# Device sync

For setup, reading, voice and connection help, see the [mobile companion](mobile_companion.md).
For the owners on each device, see the [source map](#source-map).

## Transport architecture

`CloudKitDeviceTransport` uses the private iCloud database. The shared key names the zone.
`ZoneHand.isAwaited` starts publication for any non-removed Mac device row, including a pending
one, or a device record in the zone outside the removed set. If the Mac can’t read the local
device list, any device record in the zone counts. The Mac writes the active list, transcripts
and files as they change. Chat intake checks the shared signature. [Approval authority](ios-device-pairing.md#approval-authority)
is a separate device check.

`ZoneHand` records arrivals in each conversation, sorting new sends together by press time then ID.
Files prepare in parallel. Only the head can take the pen, conditionally on that revision.
A failed fetch keeps its place through retry and restart alongside prepared and owned sends.
Turn registration, withdrawal or a saved refusal frees the next eligible send.
Stop, control handoffs and other conversations move independently. Each run
keeps its own [Stop](STOP.md#stop-the-identified-run). The bell wakes the reader, which rests a second
while a phone looks and 20 seconds otherwise. It checks pairing and retention when due.
Each road reads its held files once on recovery. Each arrival owns its retries.
Clean writers wait for changes. A whole store skips an empty last page at the same token.

Every body in the zone is signed with the pairing's key (`ZoneThing.sealed(with:)`), and a thing
that does not verify is not read. What the Mac and the phone tell each other beside the conversation
(requests to pair and the answer to them, actions and their responses, alerts, asks, arriving and
leaving) goes as a letter in the same zone (`ZoneLetter`). [Data limits](data-bounds.md#iphone-ipad-and-icloud)
cover ordinary letters, requests, withdrawals and answers. A letter too long for
its record has its message whole in a file beside it. A letter goes again under the same name, so it
is never there twice, and it counts as handled only once its work is saved. One that does not prove
itself is passed; one that could not be fetched, or whose work here could not be saved, is tried
again at the next read.

**One bell.** Each save that concerns someone at the other device also writes one small record in
the zone, `bell`, and the zone's one subscription is to that record's type. It rings for an ending,
a letter, a change of what waits for the user, and a phone that starts to look, changes the
visible chat or asks for pages. The first nonblank redacted prose rings once if the asking phone
still shows the conversation. Later growth, speech marks, pages and readings stay quiet.
A lost ring costs time only. The other device reads after its place anyway.

**What stays outside the zone**, in the database's default one: the pairing record, because the key
in it is how a device finds the zone; the Mac's presence, which a phone reads before it holds a
zone; the snapshots' status records, which are one current state each and which no subscription
watches, so one sent wakes no phone; and the alert record, because iOS shows an alert only from its own
subscription.

**Retry timing.** `DeviceSyncError.transient(message:retryAfter:)` carries iCloud’s delay to
the foreground reader and Siri Ask, even after an uncertain send. Ask otherwise checks once a second.

**Who is looking.** `ZoneDevice` is each phone's or iPad's own record: its name, whether it is
looking, its signed presence with the conversation in front there, the conversation spoken in, its
last talks' times, the newest reading of each sense and the pages it asks for once (`pagesAsked`),
so two devices never overwrite each other's. `NAPhoneForegroundPresence` sets
its 30-second beat. `PhonesLooking` on the Mac holds one fact per device: a phone is looking from
its newest word until it leaves, is removed or that save is 60 seconds old. The Mac counts
down only the time left from iCloud’s save date. An expired word can only advance the date.
Opening the app says it first, and a message sent from the app carries the same word in its own save,
so the Mac's reader is quick from the first press; the share sheet's messages do not carry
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

The Mac records a named Stop through `ChatCancelFlag` and confirms storage even before the message
arrives. The phone checks for a signed reply on reconnect and resends an uncertain Stop in the same
signed letter, with its original date, pairing, conversation and runs. An uncertain approval needs
the user’s decision. [Turn anatomy](ANATOMY_OF_A_TURN.md) · [Delivery and
face](EXPERIENCE.md#delivery-and-face)

## One conversation, everywhere

Each record has a stable name and one writer at a time. The saved zone change token
marks the reader’s place.

- **A message is one record** from the press to the end. The phone names it and writes it with its
  files in one save, whole or not at all. Until the Mac takes it the user can change it or take it
  back; that save goes through only if the record is unchanged, so the phone and the Mac cannot both
  win. Taking it hands the pen to the Mac, whose saved row keeps the same identity. Taking is not
  answering: a message that waits its turn stays the user's, and one sent into the running answer
  goes past it. What the user typed (`text`) and what
  they shared from another app (`handed`) are two signed fields: the agent gets the second as it
  gets anything pointed at outside the conversation, and only the first can take control. See
  [Share limits](ios-sharing.md#limits) for text conversion and attachment checks. While the message waits,
  the note stands on its own and the shared words open from the thing held with it. **Send now**
  keeps the shared text and any held reference separate from the note after expiry. The new
  message uses the phone’s current Chat model, thinking, speed and file access choices.
- **What the Mac holds.** A message is on the Mac's disk, under its own pairing, before the Mac
  takes the pen. It stays until settlement. After a restart an uncertain take must match the
  open, signed message and files in that conversation before the turn can start.
- **An answer is one record that grows** while a phone is looking, with the line that says what the
  agent is doing. It has the name of the row it will be saved as from its first word, whichever
  device the turn came from, so a file in it opens while it is still being written. The Mac saves it
  0.7 seconds after the last save. The first word and each commitment before a call skip that rest.
  Ready words go ahead of unrelated files. The awaited answer precedes the index and carries
  the question’s finish time in the same save when known. An open action can carry its invocation ID.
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
- **Record size.** `ZoneThing` allows 700 KiB per body. `PhoneRow.bounded` budgets 512 KiB
  for an encoded row. If it exceeds that budget and the text exceeds 64 KiB, the row carries
  a UTF-8 excerpt of up to 64 KiB and a link to **The whole message.txt**. The file travels
  separately. Remaining overflow can cost attachment previews or step details.
- **Available in iCloud.** `ZoneHand.whenLaid` waits for the conversation save. Only a separate
  phone read can bring it to that device. A drawn receipt records display, and [push evidence](apns-push.md#delivery-evidence)
  tracks alerts. None establishes that a person read the answer.
- **Two phones can answer one ask.** Each writes its own result. The Mac takes the first eligible
  result it processes, so a delayed photo can lose to a decline, and it takes the ask back from the others.
- **A file under a message** is named there with its size and hash, and is shown only if it has
  them. The words go first; each file stays owed in the Mac's `ZoneStore` until the zone has it, and
  one that fails holds back no other. A file the message no longer shows leaves the zone; a deleted
  message takes every file of its own along.
- **A saved line that does not read** is not a row. Every other row is laid in its place, and one
  quiet row says part of what was saved there does not read.
- **Removal.** A complete Mac read can remove rows it published. When a conversation leaves
  the active list, `ZoneHand.layIndex` removes its published records except unfinished sends
  and their files. Devices learn of changes on their next successful read.

In front or on a voice line, `PhoneHand` rests after a read for 0.75 seconds awaiting an answer
or action and 3 seconds otherwise. A tick joins the current page. A push, send, Stop or refresh
needs a read begun since it came. iCloud’s backoff stands. The last departure cancels the fetch.
A message wake takes one fresh page, checks letters and pending actions, takes shared sends and
updates the glance. Other groups wait for the foreground or a request. Each page commits with
its place in `ZoneStore`.
A whole store with no sweep skips an empty final write at the same place.

**The newest first.** `ZoneHand+Newest` names the last 80 rows in `newest`. When more pages
are coming, the phone fetches those rows by name before showing the page. This never moves the
saved place. Catch-up resumes without skipping intervening rows. Talk and Shortcuts follow joins,
check the named answer and search by run in bounded pages beyond the visible rows. A helper’s
answer may have its own UUID.

`ZoneHand.layIndex` publishes the order, pins and main conversation in `ZoneOrder`.
The phone reads `order.pinned` through `ConversationReader`. Phone sync excludes the raw Mac pin file.

**Partial reads.** A missing or malformed field leaves the others intact. A row needs words or an
author. Skip records with a bad seal or invalid JSON. A failed fetch leaves the place unchanged.

**Step details.** A step's input and result words leave each row as it is read, and
the digest of the words as they were sealed stays, so its signature still proves it.

**Two processes, one place.** Only the app prepares and retires the shared database, off main,
closing all three connections before replacement. It removes retired database and cache folders
and clears interrupted removals on open. The extension borrows a prepared file through
close, skips a busy one and releases it before fetching. It checks the same build and file on
return. `ZoneStore` checks the starting place inside the transaction that saves a page or clears
an expired place.

The Mac owns the transcript. The Mac reads the zone first and makes one only when it is
missing; then everything is laid again. A device whose place is too old reads from the start. What
the user wrote that the Mac has not taken stays on the phone and goes again under its own name. A
zone of an earlier pairing goes once the Mac has just made sure that it is not the current one.

Each record carries when it was pressed, saved, taken, answered and finished, and the phone returns
when the end of the answer was on screen. **Diagnostics** lists the last eight messages.

### Sending from the phone

`OutgoingSend` keeps what the user wrote until the Mac has it: `waiting` is not in iCloud, `leaving`
may be, `accepted` is there, `taken` is the Mac's. `marked` keeps the ID while a withdrawal
marker is outstanding. `ChatStore+Steps` makes one change at a time to
one message, and the user's wish, to take it back, send it now or send it again, stays on it until
iCloud has confirmed it. `UserPen` is the one way the user's message is written into the zone, for
the app and the share sheet. Signed metadata keeps the optional `viewpoint` through retries.
It names the answer revision and open action in sight at Send or as speech begins.

`ChatHeld` is the one saved record of that, `chat/held.json`: messages, unsent speech, drafts,
shares taken in and the last 64 identities of messages let go. `ChatHeldFile` writes all of it
together, so a draft, spoken words, a notification reply or a shared file is let go only once the
message that takes it over is saved.

- **Which conversation.** The Mac names the main conversation in the zone. Until the phone has read that,
  a message stands in the room without a conversation, saved and waiting, and says so. When it is
  known the message goes into it, whatever else is open. The phone begins a conversation only for
  **New chat**, or when the Mac has said that none exists: an index read whole, with no conversation
  of ours and every count an explicit zero. Anything not said is not known, and begins nothing.
- **Once.** The exact envelope is saved as `leaving` before the save to iCloud starts. When iCloud
  did not say, the message is looked for by its name after a whole read, and goes again under that
  name only if it is not there. A lost connection or an unconfirmed save leaves delivery uncertain
  until that read. The phone says so without claiming the message failed.
- **Why it stopped** (`OutgoingStop`). A saved message waits for a restored path or contact with
  iCloud. If iCloud gave a retry date the message remembers both the date and any earlier recovery,
  and goes when both allow it. A successful iCloud write clears the storage warning in Connection.
  The affected message keeps its reason and **Retry send**. A full disk or iCloud storage,
  content that cannot go and a refusal wait for a tap. Stop targets submitted runs immediately,
  alongside withdrawal. A committed message leaves the bell to finish independently.
- **Taken back.** Stop and Remove block delivery at the tap. The row waits for the held file to
  confirm the change and offers **Retry save** on failure. A withdrawal keeps the message ID
  until confirmed. Only a deliberate resend after withdrawal gets a fresh ID.
- **Bytes once.** `OutgoingAttachments` keeps one protected file per attachment. Drafts and sends
  name it. A preview or the send at the front reads it, and the last reference lets it go.

### Reading and receipts

The conversation is a header, a transcript and a box (`ChatView`), and each reads only its own. The
box owns its words, files and queue and is handed to its host once (`HostedEnvironment`), so a page
that lands, a beat of an answer or news of another conversation never draws it again. A page is
observed by its own name, and so is a conversation. Each quoted passage in a reply has the
same character count and one-tap copy as on the Mac.

The first saved page seeds `ConversationShelf` for this pairing. Each ordered page reads bodies
only where the verified name, pen, seal or time differs. The phone joins the Mac’s evidence
and its own by saved answer ID in conversation order.
From the saved bookmark or the first recorded answer, each finished reply advances the place.
The first draw starts at the first known unread answer, with a quiet line after its predecessor. A jump, a reader
partway through a reply and VoiceOver's entry keep their place. Today's activity still appears
between messages. Times describe the interval and place that activity. The lines live only on screen.

A bookmark, link or tap on a held passage opens the page around its saved message by ID.
Talk and outgoing messages stay at the live end. Scrolling at either edge reads the next page
with a page of overlap to hold the visible line. A failed lookup leaves the page in place.
If its anchor disappears, a surviving neighbor holds the page. Only overlapping pages join. **Latest** releases
the older page. Only consecutive records on the reading page can advance the bookmark, even when
a newer reply has been seen. A missing row, a break in the optional predecessor links
(`ZoneMessage.follows`) or live work stops the stretch. A whole line or attachment can retire an
alert. Reaching the final block on an engaged screen adds the conversation and completion to the
phone's drawn receipt. The phone saves the receipt and any advance together, once per change.
Phones 107 and 108 keep sending sightings without completion.

The drawer searches visible message text, cards, saved views and attachment names with `FindWords`,
ignoring case and character width while keeping the spelling on screen.
The transcript, search index and opened match use the same rows and drawings. The phone indexes
records as it reads them, including messages saved before the first search. It reads cards that
depend on Inbox afresh on each search. A record that fails to project stays unindexed and the
results say the search is incomplete. Replacing a record clears its index. Older matches continue
by date and record name. A message or file opens over the chat from the sealed record that matched,
leaving the reading place alone. Chat, search and **Recent things** use the same file slot, size
and hash from the sealed message. **Recent things** loads conversations off the main thread,
follows changes while open and keeps the later of the message and opening times.
When a local copy fails that check, the phone drops its entry and continues through the digest
cache and iCloud. The phone marks a file when only its reference is available.

### Files and versions

`MadeFetch` brings a file on a message from the conversation in
iCloud, Mac asleep or not, and asks the Mac for one version of a Make piece (`MadeFileRequest`, at
most 24 MiB, with smaller copies labeled). It checks each part against the request and byte
range, then writes in order off the main thread. Retries reuse parts only for the same pairing, version, revision and size.
`MadeShelf` excludes the [file cache](data-bounds.md#iphone-ipad-and-icloud) from backups.
A transfer continues after its screen closes. It saves a new version beside the previous
one so that viewing or sharing the existing file can continue.

The Mac pins the bytes it hashes for each upload, including smaller copies, until delivery or removal.
A press on a movie keeps the time and the copy on screen. A conversation file carries its message,
attachment and digest. A Make delivery carries the version and revision of the file delivered, including
a smaller copy. When the Make original marked from Mac chat matches the full conversation file,
the phone returns through that attachment by digest. The mark stays with that pairing and copy.

### Voice and widget records

`TalkTimings` keeps the elapsed times of the last 20 spoken messages in memory, with no words or
audio, and **Diagnostics** shows them. Once nothing more of a message can be timed, its times go
with the device's own record and the Mac writes each once to its turn trace as `phone.talk`.
[Spoken timing](ANATOMY_OF_A_TURN.md#spoken-timing) includes the phone's save before sending.
The Mac receipt interval ends when the phone learns of pickup. While the line is open that record also
names the conversation spoken in, and the Mac holds [a turn's
opening](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel) as it does for a
composer.

For the widget, `ZoneHand+Now` updates the `now` record (`ZoneNow`) with the kind of item,
its location, age and optional saved answer ID. The words stay out. A change
in what waits rings, so the widget is right though no page was sent. The same record carries
the Mac’s name when available and optional reading evidence by conversation and saved answer ID.
Changes to these alone stay silent. The phone reads the name only from the signed record for the
current pairing and shows it in [Connection](ios-device-pairing.md#move-to-another-mac). An ask this phone holds
(`PhoneRequests`) comes before it. `PhoneGlanceFacts` writes `PhoneGlance` to the App Group when
that changes; while a reading is missing the last one stands. It carries the pairing it came from,
and a new pairing or removal clears it.

Leaving Today sends each seen change in a signed `KnownWord`. The Mac matches the optional
`today` fingerprint against the current row. A Make choice sends its close and version key,
also on press, checked against Desk even before Today loads. Older peers ignore unknown fields.

Mac and phone toasts share `SystemToastCenter`, each with its own queue. A toast replaced under the
same id starts its time again.

**An answer that will be heard.** The phone marks a message whose answer it will speak with
`answerHeard`, and the Mac marks words spoken there when that Mac will read the answer aloud.
`Turn.answerIsHeard` carries it into the turn's current facts, and the agent shapes the answer for
the ear. The opening is one short sentence with the useful answer or the one assumption the user
might correct before work begins. Otherwise work starts silently. Details stay in Chat.
Quiet, missing voice and Telegram leave it unmarked. A spoken interruption can carry its
checked place in `heardTo`. The completed reply’s optional [`readOn`](ONE_DOOR.md#say) refers
to that question and reading. Only the device still holding it can resume.

## Requests and phone readings

**Senses are a state.** The newest reading of each stands in the phone's own record in the zone
(`ZoneDevice.senses`), written over in one save once a wake's readings are in: no letter, no
receipt, nothing to clear. Beside them stand the beginnings of today's movements, sixteen at most
and the first among them, because the next movement would hide the morning's first. The Mac keeps
readings and setup checks by device and source. A phone turn uses its sender’s readings alone.
Unattributed observations stay historical. Arrivals and departures remain letters.
what it had not read before (`iCloudBridge+Senses`). Arriving and leaving are events and stay
letters. The Mac taking one out of the zone is its receipt. Monitoring starts with `at` inside
or silence outside. An unknown reading or a lost monitor clears the baseline.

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
unknown. One phone’s charging at local night and confident stationary motion can suggest sleep
while away from the Mac. Several phones reporting leave the inference unknown.
`PersonPresence` combines Mac input with `PhoneSenseHistory`. A fresh movement reading can establish
departure only if its known onset follows physical Mac input. The check time determines freshness.
Activity already under way at the start of the query has no known onset. Physical Mac input can establish return. The phone's silence leaves phone evidence
unknown. Charging at phone-local night and fresh, sufficiently confident stationary motion can
support a tentative sleep reading when the Mac has no current evidence that the user is there.

`app` action `phone.request` asks the user on the paired phone for `location.current`, `photo.pick`
or `photo.capture`, with `why` in the agent's own words. The phone owns the permission prompt. The
ask sits above the composer with a yes and a no, and its alert opens straight to the camera, the
photos or the yes. It waits until the user answers it or the agent withdraws it (`kind: withdraw`,
`request_id`); it does not expire. With alerts off or in quiet hours it waits in the app without
one, and the action says so. A failure on the phone keeps the ask and says why. The ask needs a held
pairing, not the app in front. `wait_seconds` (1–120, a longer one taken as 120, default 60) is only how long the call stays
for an answer while the phone is open; after it the action returns `waiting` with the request ID.

The Mac keeps one `phone.request` row per ID in `Asked` before sending. It holds the pairing,
devices, asking turn and conversation, peer sources and file access. Trace retention has no bearing
on delivery. `ZoneHand` keeps the signed letter until pickup, and a withdrawal until the addressed
phones have taken it. The phone signs the names of the letters it has saved in its device record.
An answer also proves pickup. A withdrawal received first closes that ID on the phone. Removing a
phone withdraws its asks there while the other phones can still answer. The first answer already on its way when an ask was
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
switches, never their coordinates. The user adds and deletes places on the phone and approves pairing on the Mac.

## Remote actions and snapshots

**When pages travel.** Once publication starts, conversations and files sync even with
the phone closed. `ZoneHand+Pages` publishes each page in the zone. `MacSyncEngine`
groups other snapshots by `NAMobileSnapshotGroup`. During foreground use
(`PhonesLooking.isAny`), the Mac reads these sources and sends changes.
The phone shows saved data first. Each status read covers earlier `now.pages` changes.
A later change asks only for status under the same verified pairing. Work activity carries
run and correlation evidence for its listed turns, including empty matches. The Desk overview
leaves the experience list empty.

With no phone in the foreground, a one-time request from Siri or the Lock Screen can
prompt publication. `now.answered` acknowledges that request. Doctor repair can also
rebuild pages. The widget, alerts and letters reach the phone independently.

- **One writer.** Changes during publication wait for one following pass. Identical payloads keep
  their date and stay unsent. Approvals, Inbox and memory proposals carry a rising `revision`.
- **A failed snapshot read** can leave the last accepted data on screen. Before reporting a missing item,
  the phone needs a drawable Inbox or confirmed removal, plus a checked, locally readable snapshot
  for the relevant group at least as recent as the alert when dated. The Mac checks
  saved snapshots against their digests at startup and on change and rebuilds damaged files.
- **A page arrives alone.** The Mac packs the ID and shared `PartFaceSnapshot` in a `ZonePage`
  only when `pageRevision` changes. The owner’s epoch stays local. `PhonePages` opens new seals
  off the main thread. Each page redraws or reports failure independently. Removal waits for the
  Mac to read the agent’s pages and withdraw that page. No page rings.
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

**Acts.** `iCloudSyncEngine` opens the local mailbox before signing and sending a page action, and `MacSyncActionRouter`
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

`MobileFacePage` draws the pages the Mac publishes with the shared
renderer. Opening or refreshing Providers on the phone asks the Mac
for [current account usage](SETTINGS.md#mac--control--providers). The phone carries
`openingProviders` with the same dated `pagesAsked` request on each presence update until
the Mac answers. The Mac checks the accounts and refreshes Providers before publishing the
requested pages and acknowledging delivery. Older phones show the latest published reading.

Table edits include the element ID, changed fields and opening text. A mismatch with
current text leaves the draft on the phone.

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

The phone checks the contact’s `revision` before replacing a thread or retiring local sent lines.
For an undated thread it compares the last line.

## Source map

| Area | Owner |
|---|---|
| Shared transport and wire format | `DeviceSync/` in NativeAgentShared: `CloudKitDeviceTransport`, `BridgeMessage`, `DeviceCloudKitPreflight` |
| The conversation's zone | `DeviceSync/Zone/` in NativeAgentShared (names, sealed things, the store, the reads and `UserPen`); `BodyRuntime/PhoneSync/Zone/` on the Mac; `Sources/Sync/Conversation/` on the phone; `NotificationSupport/ConversationHold.swift` for both phone processes |
| Mac pairing, snapshots, actions and letters | `Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/`, the letters in its `iCloud/` |
| Phone connection | `iOS/NativeAgentMobile/Sources/Sync/iCloud/` |
| Phone page adoption | `Sources/Sync/Conversation/PhonePages.swift` |
| Desk edits, page outcomes and Inbox decisions | `Sources/Sync/iCloudSyncEngine+Commands.swift` |
| Phone chat | `iOS/NativeAgentMobile/Sources/Chat/`; its screen and drawer in `Sources/Room/` |
| Attach menu and picture preparation | `MobileAttachmentMenu.swift`, `PhoneCamera.swift`; `MobileChatAttachmentPreparation.swift` sizes a picture for Chat or the photo request and keeps when it was taken (`PictureTaken`), and where only while the Location sense is on; a picture chosen in Files keeps its own size and bytes, with only the place taken out |
| Voice | `iOS/NativeAgentMobile/Sources/Voice/`; `ControlSupport/VoicePressIntent.swift`; `LiveActivity/PhoneVoiceWidget.swift`; `Speech/` in NativeAgentShared, which the Mac uses too |
| One glance | `ControlSupport/PhoneGlance.swift`, `Controls/PhoneGlanceWidget.swift`, `Sources/TurnActivity/PhoneGlanceFacts.swift` |
| Phone senses and presence | `iOS/NativeAgentMobile/Sources/PhoneSenses/`; on the Mac `PhoneSensesGuide.swift`, `PersonPresence.swift`, `PhoneSenseHistory.swift`, `PhonePlaceHistory.swift` |

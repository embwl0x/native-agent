# NativeAgent mobile companion

Use the iPhone or iPad as a surface of the Mac agent. This guide explains what
the companion can read or request, how it speaks to the body, and how phone
input and senses reach it. [Pair with the Mac](ios-device-pairing.md)

## What the mobile app exposes

`ContentView` presents Chat, Table, the agent's named tab, and Control.
`ChatStore` owns the phone's selected conversation, draft, send queue, and
reply presentation. Cached Mac readings can remain visible when the Mac is
away. New replies and actions need NativeAgent open on the awake Mac.

A transcript refresh settles a pending send when the Mac has saved a terminal
reply for that exact run. Only the run's own evidence closes a send: that reply,
or the Mac's signed receipt naming the turn that read it. Row order proves
nothing; another run's answer leaves the wait open. A saved reply reads as live
delivery sends it: a turn that ended waiting on the user, interrupted or
stopped is incomplete, a failed one failed. **Steer** offers a queued message
to the Mac's open turn: words through the steering action, a message carrying
a photo or file as its own signed chat message, which the Mac's turn admission
reads into the open turn the same way. The phone saves the sequence with partial reply text
so a delayed older update cannot replace it after relaunch. Older saved text
without a sequence can still receive a streaming update that preserves those words.
[Navigation](WHERE_THINGS_ARE.md#iphone-and-ipad) · [Control](SETTINGS.md#iphone--control)

`MobileFacePage` draws Mac-published pages using the shared `FaceView`.
Open Table for work, Today, and Helpers. Open the named tab for the agent's
Home, Memories, Personality, and capabilities. `FaceRowView` offers row
actions by swipe or long press where enabled. `MobileFacePage` opens the
row's linked page. Destructive row acts ask for confirmation.

`ContentView` supplies the Advanced entry to root Control, where
`SettingsViewFull` shows **Trust**, **Providers**, and **Connectors**
alongside device settings. `AdvancedView` follows the Mac's published phone
layout. Its **Power user** section, when present, opens **Mac Tools** and
**Diagnostics**. A failed layout refresh reports its cause alongside the
last accepted layout. Before the first usable layout, keep NativeAgent open
on the paired Mac and refresh from **Layout unavailable**.

`MacToolsView` uses `PhoneMacControlAction` for Mac notifications, Spotlight,
and output-volume targets. The Mac's Trust and integration policy govern
these requests. The final Trust read checks Pause, remote access, and the
action's category, including System Control for volume. `MacVolumeRequest`
supplies the absolute volume bounds for the phone form, signed request, Mac
action, and system write. Mac Tools labels incomplete Spotlight searches as
partial, including when the Mac captured zero complete paths.

## Voice notes

Tap the composer mic for dictation. Hold it for 0.3 seconds for a voice
note and release to send. Slide left past 70 points to cancel, or up past
65 points to lock and keep recording hands-free. Tap **Send** when
finished. VoiceOver offers record, lock, and cancel actions.
`ComposerVoiceMicrophone` handles the gesture. `VoiceInputController` owns
capture and final recognition. It uses `MobileSpeechAnalyzer` on supported
devices and languages, with microphone and Speech permission. The composer
submits recognized text. On Stop, the phone shows **Waiting for final
recognition · Cancel to discard** until the final words arrive. `ChatView`
sends a held note separately from existing draft text and attachments. If the send
cannot be queued, its words stay in the draft for **Send** after reconnecting.
Changing conversation or leaving the app cancels ordinary capture.

## Talk mode

Tap the phone button beside the composer mic, or use **Talk** in
[Shortcuts](siri-notification-actions.md#iphone-and-ipad). `TalkModeController`
holds on-device listening, captions, and spoken replies for the selected
conversation. A final recognized utterance enters the ordinary Chat queue.
`TalkModeController` queues complete sentences as reply text streams and
speaks the remainder at the terminal reply. Final spacing corrections
preserve queued speech. A change to words already queued stops it and shows
the reason. Talk uses the name and language resolved by the Mac's
`VoicePreference`. If that voice is
missing on the phone, download it in **Settings → Accessibility → Read &
Speak → Voices**. If the Mac preference is missing or names an unavailable
voice, open NativeAgent on the Mac, select an installed voice if needed,
and sync again. Quiet mode suppresses sound and keeps captions and
listening available.
`TalkModeController` presents the call's Live Activity when enabled.
`PhoneTurnActivity` owns the separate work indicator.

An active talk session can keep its audio route in the background. **End**
closes the talk session. Accepted chat work remains in that conversation.
With **Speak replies** enabled, Chat reads completed replies aloud. Sends saved
with their Talk origin stay text-only in Chat after **End**, including after
relaunch or resubmission to a new pairing. Older saved sends lack that origin
and follow the ordinary Chat speech setting.
Incoming speech can interrupt playback while the Mac continues its work.

## Where the user is

**Control → Places** lets the user save a place and enable reports of arrival
and departure. `PhonePlaces` keeps the saved place locally and publishes an
enabled place's name and transition. Monitoring enabled places requires
Always location access.

**Control → Phone senses** exposes individually opted-in readings.
`PhoneSenses` owns setup and publication. It sends paired readings to the
Mac, where relevant context can reach the selected AI provider.

| Reading | What it can share |
| --- | --- |
| Motion | Activity estimate and confidence |
| Focus | Whether Focus is on |
| Sleep clues | Charging and phone-local night |
| Battery | Battery percentage |
| Headphones | Audio-route category |
| Connection | Network type |
| Apple Music | Playback state and available title and artist |
| Photos today | A count of visible photos dated today, marked partial with Limited Access |
| Location | Last known position for the paired Mac to read |

Place transitions omit coordinates. Location is the sense that shares
position. Turning a sense off retires pending observations for it.
Already accepted records follow the owning store's bounds.
[Setup metadata and privacy](../PRIVACY.md#icloud-and-phone-data)

`PersonPresence` combines Mac input with `PhoneSenseHistory`. Fresh
movement can establish departure when it follows known physical Mac input.
When that input time is unknown, phone motion remains an observation and the
phone-derived departure time is unknown. Physical Mac input can establish
return. The phone's silence or unreadability leaves phone evidence unknown.
Charging at phone-local night and fresh, sufficiently confident stationary
motion can support a tentative sleep reading when the Mac has no current here
evidence. [Data limits](data-bounds.md)

Three kinds of phone evidence stay apart. A phone turn says the user sent it
from the phone, never that the user is on the phone now. NativeAgent being open
on the phone is concluded only from the signed foreground presence the phone
writes while the app is active or Talk is on, 0 to 60 seconds old by this Mac's
clock; a pairing change or a new bridge setup forgets it, and other signed phone
messages renew contact but not that. A reading or place transition
is presented as current only within the same 15-minute freshness bound; after
it, the place and readings are dated history.

`PhoneRequests` separately presents a Mac request for a user-mediated phone
operation, such as taking a photo or sharing a location. The phone owns the
permission prompt and sends the request's correlated result.
`MacPhoneRequestChannel` owns the pending Mac request. Before sending, the Mac
records the issued request (its id, kind and the asking turn's peer sources) as
a `phone.request.issued` trace row; a request whose row does not save is not
sent. A still-waiting operation consumes the result directly. A result that
arrives after its wait ended is matched to that row by request id, so it
survives relaunch: a completed photo request keeps its photo under
`generated/phone/<issued id>.jpg`, and a `returned` happening on the `phone`
door names the request, its kind, its status and the photo's path, carrying the
asking turn's peers. When that turn was steered by another agent, or its row
cannot say, the return is recorded without owing a thought. The return repeats
no values. A result for no issued request is recorded as a `world` happening
with no file written. The photo and the happening are saved before the message
is marked seen; if either fails, the message stays for the next read.

## Transport architecture

`CloudKitDeviceTransport` uses the user's private database. `BridgeMessage`
carries signed chat and control envelopes. `NAChatMessageCodec` owns size checks.
CloudKit stores qualifying larger attachment envelopes as encrypted assets.
The inline record value budget is 800 KiB and the asset payload bound is
48 MiB. `ChatAttachmentTypeResolver` supplies the 10 MB per-file limit for
the chat picker and Share extension. [Sharing](ios-sharing.md) ·
[Pairing and signatures](ios-device-pairing.md#approval-authority)

`PairedMacClient` submits phone chat. The Mac's `iCloudBridge` checks
incoming messages and routes admitted chat into the Mac body through
`ICloudIncomingTurnForwarder`. The same turn owners serve the other chat
surfaces. Reply identity correlates the answer to the original send.
The phone receives chat progress and notices through the same CloudKit
message path as replies.
While the agent works, the phone renders the turn's one presentation, the
`TurnPresentationState` Telegram's card renders: the Mac folds the turn's events
through `TurnPresentationReducer` and sends its `presenceLine` as a `writing`
movement only when the line changes. The line says the Mac heard the message,
names the running step ("Opening Calendar") or the call being written, and puts
"Waiting on you" first once a step filed an approval, in the reducer's sanitized
words. From the turn's first words it is silent for good, a retry included. The
forwarder sends it for the phone's own turns and the phone's session delivery for
turns routed to the phone; that bound route owns its run, so the live turn relay,
which serves the current Mac conversation's turns, sends nothing for it. A routed
turn that ends with no saved reply after showing movement sends its live ending
(final, cancelled or error) to the same device. The phone shows the line as the
hint under the pending bubble, refuses it once the reply has words or an accepted
sequence, clears it and the saved activity on accepted text, and settles it at the
ending, offscreen included; the hint is never reply text.
`MobileChatTerminal` classifies completed, incomplete, failed, and stopped
endings. Silence leaves the corresponding wait open. The Mac records a signed
Stop through `ChatCancelFlag`, including when it arrives before the chat.
The iCloud transaction retains admission and delivery evidence.
[Turn anatomy](ANATOMY_OF_A_TURN.md) ·
[Delivery and face](EXPERIENCE.md#delivery-and-face)

### The bell

`CloudKitDeviceTransport` makes a best-effort signed `chat.bell` write
after saving a message. It names the latest 32 sent records. The reader
fetches and verifies unclaimed records by ID. In the checked serial drain,
a missing listed record keeps the result incomplete and remains eligible for
another read. Other per-record fetch errors survive coalesced passes, and the
result carries the total accepted delivery count. The concurrent Mac control
drain logs fetch failures and returns its accepted control count. By-ID reads
leave the cursor in place. When the bell is absent, the regular query can
advance the cursor from query evidence. A signed correlated outcome supplies
evidence of the message's result.

Once CloudKit accepts a chat send, the Mac finishes writing its receipt and
settling its retained publication even if the receive task is cancelled.

`NAPhoneForegroundPresence` sets a 30-second foreground heartbeat and a
0.75-second receive interval. The Mac bridge adds a fast bell-first read at
that interval while signed foreground presence is less than 60 seconds old.
It queries when the bell is unavailable. During an active drain, the timed
read checks for controls by bell and query.
`NAMacPresence` sets the Mac's independent 20-second bell and query beat.

### Chat history pages

The signed `chat_history_page` action accepts `sessionId`, `limit`, and an
optional message ID. `beforeId` reads up to and excluding that row.
`throughId` uses it as the inclusive boundary. With neither cursor the Mac
reads the newest rows.
The response includes `messages`, `hasOlder`, and the acknowledged
`transcriptGeneration` when available. The phone uses that generation to
reject a page older than the chat it already has.

The Mac publishes one chat status for all paired readers. It keeps the
per-chat Other Rooms arrays for existing phones and reuses each encoded
chat for the 2 MiB file limit and the compressed status limit. Removing
attachment previews only requires re-encoding chats with previews.

The phone shares the redacted exchanges from the latest accepted chat
snapshot. Each chat keeps the Mac's selection in its original window.
Opening earlier history adds exchanges in the newly visible interval,
excluding the chat itself. The phone adds nothing from outside that
snapshot. A missing Other Rooms field, an unavailable or unlisted chat,
or a page without the matching generation cannot extend the selection.
A full refresh replaces the shared set even when an active conversation
is retained. Changing the pairing clears it.

Chat and the session list can arrive in either order. The phone keeps the
published message boundary, generation and exchange IDs for each window
in memory. When the list changes it checks which windows now belong to
listed, unarchived conversations of the current pair and generation.
Newly eligible chats regain their exchanges without another sync or file
read. Losing eligibility removes the chat's exchanges and rechecks any
earlier history that could have drawn on them.

The Mac selects the page while it holds the transcript lock. Later
appends and edits belong to the next reading. While the session index
still names an earlier file version, the action returns the current page
without a generation. A background snapshot requires a confirmed generation.
Approval publication records the count and file version with the generation
and advances the generation of any conversation that mirrors the card.

On first use the reader checks the cached row fields and remembers cursor,
run, group and card positions. A cold transcript needs a checked read.
Subsequent pages reuse those positions and inspect new rows. The page
includes the tool outcomes for each run's last reply and counts a tool
group across page boundaries. Only the last card in a run of matching
declines or failures appears, with its full repeat count. The Mac prepares
previews for the selected messages and applies the 256 KiB response limit.

## Remote actions and snapshots

`MacSyncEngine` publishes Mac-owned snapshots. `MobileSnapshotBuilder`
caps `faces.json` itself at 4 MiB. It replaces the largest encoded pages
first with `face_budget_exceeded` unavailable snapshots until the file fits,
using page ID to break equal-size ties. `NAMobileSnapshotStatusCodec` checks
the transport group separately.
On the phone, `PhoneFacePages` isolates page decode failures. Healthy
siblings remain readable and the malformed page carries its cause. Other
snapshot files use whole-document decoding.

`iCloudSyncEngine` reads projections into the paired phone cache and sends
action requests. Settings and lightweight sync share one ordered reader per
file for Trust, personality, connectors, and health. Settings feedback reads the
latest published availability, including for Faces.
`MacSyncActionRouter` checks phone authority and invokes the
requested body owner. A Face submission carries its row call and the drawn
page's `expectedPageRevision`. Forms also carry their own `formRevision`.
A changed page can return `stale_row` and ask the user to read it again.
The phone verifies the signed response against the original message,
transaction, and action. An `outcome_unknown` response leaves execution
unconfirmed. Follow the original transaction and check the Mac before
repeating a consequential action.
Protected credential entry goes through the Mac. [Action protocol](approval-schema.md)

Use the row's signed `faceRead` demand to read a document or page beyond
its projection. `iCloudSyncEngine` uses one reader to check the request identity,
cursor, and revision across chunks. It checks cancellation and the current pairing
lifecycle after decoding a structured page. `MobileDocumentPage` shows
**Cancel waiting** while the document read awaits the Mac. Cancelling ends the
phone's wait and leaves the sent read with the Mac. Structured page demands
release their owner when the page closes.

## Notifications and sharing

`MacSyncMobileNotificationRelay` publishes alerts and
`NativeAgentBridgeNotificationScheduler` handles signed notification records
on the phone. [Phone alerts and delivery evidence](apns-push.md) ·
[Siri and notification actions](siri-notification-actions.md)

Phone-local preferences also use the Mac's `setting.get` / `setting.set` door.
These requests share `phone.request`'s **iPhone Notifications → Write** switch
in **Trust → Apps and features**. Off blocks reads and changes even under
Full Mac.
With NativeAgent open on the phone, `setting.get {setting:"phone.settings"}`
returns the phone's own directory; its returned ids reach the same owners as
the native controls. Signed `PhoneRequest` kinds `settings.read` and
`settings.write` carry these operations. Enabling senses, saved place sharing
or work Live Activities uses the existing phone request sheet for consent;
appearance and lowering do not. A failed execution checkpoint leaves the
request queued with its existing consent requirement. Requested inspection includes disabled saved
place names and switches, but never their coordinates. No value is copied into Mac defaults.
Once presented, the request waits for the user or the settings action.
The Mac call still receives the enclosing operation's deadline from its action
owner, so that outer wait remains a separate limit. Exactly one paired phone is required. New place
capture, place deletion and pairing/repair remain phone setup actions. See
[Settings](USER_GUIDE.md#settings) for the user and agent contract.

The agent reads home first for the iPhone's last-reported senses and their ages.
The `pairing` page points to those readings and gives the phone senses setup guide.
The agent can ask the paired phone through `app` action `phone.request` for
`location.current`, `photo.pick` or `photo.capture`; `phone.location` asks only
for location. Keep NativeAgent active on the phone and choose **Share location**,
**Choose photo** or **Open camera**, or cancel. Location and camera permissions
apply. Live requests use the pairing's current connection facts and signed
foreground presence from the phone app in the last minute; without it the request
returns that foreground was not confirmed. When reachability is unconfirmed, the request
returns the pairing's reason immediately. Requests use CloudKit, one at a time.
`wait_seconds` sets `expiresAt`
(1–120 seconds, default 60, or 90 for `phone.location`). The phone checks expiry
before presentation. After restart, an executing request with no saved result
asks the user to cancel it. If the Mac's deadline expires during the Write
permission check, it skips the send. After sending, the deadline ends the call
like any call that ran out, with its outcome unknown and without the request id;
a later answer returns as described in [Where the user is](#where-the-user-is).

The Mac publishes separate snapshots for sessions, trust/providers, approvals,
inbox, memory proposals, tools and other mobile views; Desk and memories reach
the phone as Faces. The Desk group carries only `work_overview.json`.
The iPhone refreshes its catalog from the tools snapshot. A catalog delivery
must contain that file to renew freshness.
Approvals, Inbox and memory proposals publish under a `revision` that only moves
forward: equal content keeps the committed file's revision, and changed content
takes the later of the Mac clock and the committed revision plus a millisecond,
so a relaunch or a backward clock never publishes an older-looking set. A
missing committed file is the first publication; a committed file that cannot be
read or decoded fails that write, and only the integrity repair that rebuilds it
starts its revision again from the Mac clock. Event times inside the rows stay
their own. Saved snapshot failures for files no longer in the manifest are
dropped, and the phone decoder drops retired file names instead of refusing the
bundle.
Snapshot files other than `faces.json` use whole-document decoding. Malformed rows, oversized data or
failed acquisition report their exact source in snapshot health and retain the
previous accepted data as unavailable; no survivor list becomes the snapshot.
Unknown face seats, styles, tones and action roles are decoding failures; a
malformed optional face or experience element cannot silently become absence.
Phone Refresh rereads received snapshots; it does not request a new Mac publication.
Snapshot payloads are state. Required installed-phone fields keep their names,
types and bare-object shape. Overview and organism hold their last payload and change time through
`MobileSnapshotBuilder.state`: equal non-clock state returns the committed file's
payload, including its clocks, across launches. Comparison uses the file's encoded
date precision; unreadable saved copies report their file's build failure.
Integrity repair explicitly reconstructs the affected derived files from their canonical
producers, including failed files whose cached digest is absent. An unreadable
byte comparison is logged and the producer's coordinated replacement proceeds.
A completed write or a checked byte-for-byte match supplies publication bytes
and a candidate digest.
The writer checkpoints publication confirmation with the digest after CloudKit
accepts the group. Older digests still load for local integrity checks.
Ineligibility preserves open skips and leaves the changed pages eligible for retry.
Replacement failure remains a named failure for that file.
Health carries the engine's `launchedAt`; the phone derives uptime from it when drawing.
Every encoding writes that field. Existing snapshots without it decode their `startedAt` launch;
a present but unreadable `launchedAt` fails decoding.
Outside a rebuild, equal Health facts reuse committed bytes that carry
`launchedAt`. A rebuild or a `startedAt`-only snapshot gets fresh bytes.
Telegram preserves the actual successful-poll evidence while retaining `observedAt` for equal state. The first state is dated
at its launch read; a changed state advances time by at least one encoded unit
(milliseconds for overview, seconds for organism's Date codec), even across a clock correction.
The writer compares digests of the complete canonical sorted-key payload.
Equal confirmed digests skip file reads. The armed file observer verifies all
retained managed files at startup and whenever change coverage is uncertain.
Otherwise it combines changed filenames across pending writes and checks only
those files against their wire digests. A change to `snapshot_skips.json` alone
checks the skip ledger without hashing snapshots. The observer invalidates
damaged files' digests before repair. There is no clock-exclusion map.
An unchanged, confirmed payload writes no snapshot, digest metadata or
transport notice during an ordinary pass; integrity repair and requested
republication keep their explicit demand. Valid committed state retains its producer clocks;
repair reads the stored change clock independently of the full payload. An equal
decodable state retains its clocks; a changed or damaged payload advances from
the newest of that stored clock and the reconstruction time, even after a backward
clock correction. Damage to another field cannot discard an intact `capturedAt`
or `generatedAt`. Reconstruction without a readable prior clock dates the copy at that event.

| Bare payload | Wire fields | Meaning |
| --- | --- | --- |
| Health | `launchedAt: Date`, `startedAt: Date`, `uptimeSeconds: Double` | Engine launch and the compatibility fields for launch and elapsed time. |
| Telegram | `observedAt: Double`, `lastSuccessfulPollAt: String?` | Change time in Unix seconds and the owner's actual successful-poll evidence. A newer poll is published. |
| Organism | `generatedAt: Date` | Change time of the final mobile state, after Desk attention/availability is included; the existing ISO 8601 string codec. |
| Work overview | `capturedAt: String` | Change time as fractional ISO 8601; installed phones' display and disk-cache guards accept newer and refuse older/equal state. |

Work overview encodes its enum-keyed owner
counts as alternating kind/count pairs sorted by kind, preserving their array
format. The builder reuses the encoded overview and routing preferences when
their inputs agree. Phone readers and the CloudKit cache use
the overview's `capturedAt`. Telegram uses `observedAt`, organism uses
`generatedAt`, and the status shortcut dates that
organism state. Malformed overview bytes or an invalid cached clock are saved as
`.json.unavailable` before replacement. A file read error stops the update.
Trust carries a date only when saved in policy.
Mac last-seen continues to use transport confirmation and
the pairing heartbeat, independently of unchanged snapshot age. Settings Connection
reads `PairedMacClient.lastSeenAt` with `NAMacPresence.phoneWindow` (300 seconds),
and calls it **Mac last seen**, rather than dating the most recent snapshot.
`lastSeenAt` reads the bridge's single authenticated contact timestamp. Connection
facts use that same window and change to waiting when contact expires, even if a
CloudKit read stays open. Silence cannot declare the Mac stopped or settle a send.
The open phone reads signed Mac presence on its contact loop. A missing or failed
read retains its cause and prior contact; it cannot renew availability.
Snapshot delivery age is descriptive, with no 30-second stale verdict. A reported
group rebuild failure still marks that group's rows stale, and missing deliveries
and clock mismatch remain visible. Desk delivery age advances only when the
received bundle supplies the accepted `work_overview.json` shown on the phone.
An unavailable work source carries its reason without a dated synthetic activity; the phone
retains current activities until canonical terminal evidence, explicit opt-out
or ActivityKit ended/dismissed events arrive; missing rows and age do not end work.
Faces keep their epoch while their content is unchanged. Diagnostics carries
the health owner's start time; Privacy omits its inventory read clock. Telegram's
face omits the idle poll clock and formats reply/diagnostic dates absolutely,
so rereading the same status does not change its words.
Today's Thinking counts carry no event time: they describe day/week totals.
Its undated row follows dated timeline rows, and rereading unchanged counts
does not change the face's time or epoch.

The Mac presence owner publishes on launch, app activation/deactivation, Mac wake,
network regain and completed conversation edges. Its single deadline renews
presence 240 seconds after a publication completes, within `phoneWindow` (300 seconds).
The remaining minute covers acceptance and the phone's next contact read; an
unanswered or failed CloudKit operation does not prove availability. The independent
20-second receive lifetime starts with transport setup and ends on teardown;
presence failure, ineligibility or an open publication cannot hold it. A held chat
drain keeps its one queued follow-up and reads controls and outstanding phone
request results meanwhile. Presence publication writes only canonical presence.
`Mac presence accepted` in the DeviceSync log counts accepted writes.

Snapshot, catalog and presence publication read the existing pairing key through
`DeviceSyncStorage`, off the main actor, and recheck lifecycle eligibility before
sending. A missing or unreadable key remains a publication failure and never
creates replacement authority.
Mac sense/place ingress and cancelled/interrupted chat recovery perform checked
history and ledger reads/writes through `DeviceSyncStorage`. Acceptance follows
completed persistence. Phone setup restores signed contact evidence through that
same off-main storage owner, publishing through `LatestRead` under its setup
lifecycle fence. Signed messages and actions publish committed contact evidence.
If an older signed event arrives, a checked read can publish the newer record
already on disk. A verified foreground signal can advance live contact. Only a
checked store read or commit clears a store fault. Missing evidence leaves
contact unobserved, and unreadable evidence stays unknown.
Phone connection standing reads the bridge's existing contact owner. A retained
read failure outranks a held successful contact; missing contact stays unknown.
Request silence has no local expiry verdict.
For a terminal error without a saved reply, `iCloudBridge` must send or durably
retain a signed, publishable error envelope for the request, session, and phone
route before ingress finishes the request.

On the phone, receive-ledger restoration, encoding and file writes use serial
`VolumeIO`. Ingress and held-record replay wait for checked restoration; an
unreadable ledger is preserved and blocks admission with a storage repair message.
The separate verification-history defaults record uses `MobileLocalStorage` for
off-main restoration and encoding; its own read failure preserves that record
without treating diagnostic history as authority over other messages.
An unhandled Mac record retains its failure and keeps the transport cursor
unacknowledged. Refusal count and age cannot mark it handled. Pairing-material
changes can reconsider the specific admission cause; there is no generic launch
replay or one-day expiry. Accepted chat replies dispatch to listeners before recording the seen receipt;
failed saves leave the original record eligible for delivery. Equal ledger bytes
are not rewritten. Issued I/O owns its physical completion. Explicit inherited
budgets remain caller policy.

The phone skips byte-identical cache writes. Connection presence is independent
of snapshot age.

For a damaged projection, ask the agent on the Mac to run
`app {"action":"doctor.repair","args":{"check_id":"icloud_bridge_state"}}`.
That existing repair reaches `MacSyncEngine.repairPhoneSync`, rebuilds and republishes
phone views, and requires a later healthy reading to prove recovery.
A CloudKit status write superseded before it sends leaves delivery unconfirmed
and adds no repair for that attempt.
Each Mac snapshot publication pass awaits the page owner's snapshots through
`sync.owner.pageFaces()` and stages `faces.json`: a dictionary from page id to the shared
`PartFaceSnapshot`, retaining its source epoch, availability, face, error and
owed state. No second page model or epoch is kept by sync. An empty owner read
stays an empty dictionary; it says nothing about removal or readiness.
Failed or unavailable faces retain the owner's status and error.
The current phone decodes each dictionary entry independently off main. A malformed
entry draws its own `bad_face` failure while readable siblings remain. Its local failure
uses the dictionary's page id and no decoded version or source epoch (`sourceEpoch: 0`);
it does not assert an owner revision or repair obligation. Missing or unreadable files
retain the accepted pages and the file's existing read-health explanation. An empty
dictionary contains no pages; it proves no removal. Additive unknown fields are ignored.
`PartFace.Style`, `Tone`, `Action.Role` and `PartFaceSnapshot.Status` are frozen wire
enums; future kind tags are open strings, introduced with their elements.
Document sections carry the open `block.kind` and one compatibility note in `rows`:
**Update NativeAgent on this iPhone to see this.** Current doors draw the block instead;
installed phones draw the note and retain the page's other sections. Helpers' briefs use
this shape. Unknown kinds draw the same note without losing their page.
Pairing invalidation clears the phone's in-memory faces with its other
projections. The new pairing supplies its own faces; a missing delivery never
authorizes showing the previous pairing's pages.
The file publishes alone in the `faces` group, CloudKit status
`mobile_snapshot_faces_v1`. Phones that support faces observe its CloudKit record;
phones before faces ignore the group.
When the writer is idle, face publication notifications request a work-activity
pass. While a pass is active, they mark faces dirty. The pass consumes the
pending changes at face capture and flushes changed bytes at its publication
boundary. Changes arriving during or after capture queue one follow-up pass.
The writer keeps the face digest in memory and skips writing equal encoded bytes.

The off-main `MobileSnapshotBuilder` encodes pages independently and assembles the
same dictionary in page-id order. Above the deployed phone's 4 MiB `faces.json`
ceiling, the largest encoded pages become `unavailable` until the file fits
(equal sizes use page-id order). Each keeps its id, part, version, source epoch and
owed state, with `face_budget_exceeded` explaining its size, the shared budget and
how to read or reduce it. Its content and levers do not enter that phone copy.
Other pages keep their encoded values. The existing unavailable/error shape is
readable by installed phones; no enum value or required field is added.
The Desk's standing table leaf can carry a redacted drawing in its existing
text field. The Mac reads the exact retained board revision named by that leaf.
The iPhone draws it with the shared interactive canvas. Touch and Pencil can
move, resize, draw and place elements. Table tools open the note editor and
cross off or remove a selected element. VoiceOver and hardware-keyboard
navigation follow the same measured element frames. Each edit sends an element
ID and the changed fields, when present, through the existing signed
iPhone-to-Mac action channel. The Mac and iPhone editors both send the opening
text when they update an existing note. The Table writer compares it with the
stored words under its write lock and refuses a mismatch. The phone keeps its
draft. The Mac shows the conflict on the table and continues later queued actions
on the same element. **Cancel waiting**
pauses the reply wait, and **Resume waiting** checks the original request
from the same Desk session. After a signed reply with an unknown outcome,
**Check table** compares the requested change with that element in the committed
Desk drawing. Other elements can still be edited. Older phones continue to read
the same drawing and leaf fields. If the revision is unavailable or
the drawing would exceed either face budget, the Desk remains available and
the table reports that its drawing is unavailable. When a revision read fails
and the faces publish, sync status reports the unavailable drawing. The next
snapshot pass retries the read even if the page revision has stayed the same.
Table slices use the received Desk drawing and its live card facts. Tapping a populated slice opens the table fitted to those elements.
**Show the whole table** returns to the overview from a focused view. An empty table or a slice with no matching elements displays a
plain note. If the drawing is unavailable, the slice displays its `alt` words, as older phones do for the `leaf` envelope. A malformed
drawing displays the table's decode error. The optional `ids` key carries exact table element IDs.
If even these unavailable entries cannot fit, the file fails with its actual size.
The shared codec still checks its 800 KiB status and 8 MiB uncompressed envelope
limits. An encoding, envelope, write or publication failure retains its own cause
through the existing skip accounting.
Trust reads and run encoding keep their actual failure in that accounting.
If a Face action's readback exceeds the response budget, the signed receipt
keeps the effect verdict and bounded refusal detail. The phone displays the
readback notice separately. Refreshing the page reads the current state.
Other response preparation errors leave the action
unacknowledged. Source-key cancellation returns a failed session lookup's cause.
Progress delivery and asset/status secret reads report their causes to transport health.
Unchanged unresolved failure maps preserve `snapshot_skips.json` and its
`_observedAt`; only a changed failure or proven recovery changes that file.
For snapshot commits that write this ledger, the Mac records superseded
publication as a typed skip reason. Doctor reads that reason as pending
publication independently of the saved detail.

An oversized outgoing transport group fails that group without shedding files;
the page-file budget above is applied before that transport check. Unreadable
staleness bookkeeping stays preserved and unavailable. Chat replies use the
bridge/transcript owners across lifecycle changes without a per-chat transport
nudge or transcript backstop read.
All snapshot scopes hold one writer through publication and staleness bookkeeping.
Pairing reclaim requests republication through that writer.
Publication carries committed wire bytes and reads only unchanged files; scope selects payloads.
CloudKit initializes the phone's local
snapshot and mailbox directories through `enableCloudKitSnapshotCache()`.
Response reads and retained action files run through Shared `VolumeIO`;
`PhoneSigningIdentity` owns asynchronous signing. Snapshot pairing
changes address the sole CloudKit cache root; connection repair reconciles only
its local responses and transaction ledger.
Mailbox response reads decode their outer string dictionary and canonicalize
and verify its signature inside that same off-main operation. The main actor
checks lifecycle, repair state and the captured pairing key before adopting
the decoded value and verification result; missing responses stay unresolved and
unreadable responses retain their existing error path.
VolumeIO admits only resident regular files before reading bytes. Dataless
placeholders report unavailable acquisition, never empty or damaged content.
Its shared continuation releases a waiting caller on Stop or an explicitly
inherited deadline; it adds no default deadline. Queued work that has not started
is skipped after cancellation; issued filesystem operations retain their own
completion and cleanup. A write whose wait ended has an unverified commit,
never proof of non-dispatch. Off-disk copies retain their staged
source until physical completion, even after their caller stops waiting.
`iCloudSyncEngine+Snapshots.swift` composes refresh through Shared's `LatestRead`;
`SnapshotReading` owns replica/byte decoding and `Transcripts` owns reconciliation/history.
Lightweight and targeted readers share each snapshot's owner.
Foreground, grouped, and pull-to-refresh graph reads publish through `graphRead`.
Only graph data or read diagnostics advance publication, so an absent file
leaves earlier in-flight reads eligible to publish.
Activity publishes Inbox and work overview
once through the Inbox owner before queuing Memory reads; push recovery records
Inbox acceptance immediately. A narrow read cannot retire another snapshot's pending
read. Every Trust reader (lightweight, Settings, provider controls and direct Trust)
uses `trustRead`; pairing invalidation clears the phone's policy through
its `write`, retiring pending Trust reads. Missing or damaged
Trust reads preserve the accepted policy and report unavailable evidence. The
phone's Settings screen draws Mac-owned rows from the shared `settings` face
in `faces.json` and sends their actions through `faceAction`. Lifecycle guards
protect transport/root replacement.
Snapshot loaders return value and health together; only accepted publication updates
the engine's diagnostics. Refresh outcomes carry the diagnostic text from that acceptance.
The phone displays Mac-owned state without separate tool or policy authority.
Desk kinds and statuses live in Shared. The phone derives status choices from
that vocabulary, keeping an existing blocked value visible without offering it as a destination.

## Notifications

Live Activity registration cleanup writes `notifications/push_tokens.json`
only when retirement changes the checked registration, including when the
user has disabled Live Activities.

The Mac's notification router owns approval, Inbox and Desk alerts. The phone
renders their snapshots and reports snapshot health; it does not create local
approval or Desk alerts, seed notification baselines, or retry alerts on snapshot
refresh. `InboxStore` owns inbox refresh; `MobilePushNotifications.swift` owns the request
for notification permission; `iCloudSyncEngine` exposes the approval snapshot's
health (`snapshotHealth`). Permission failure is
reported by the request, never treated as a posted alert.
The APNS registration cache distinguishes absence from a malformed present
record: unreadable bytes are retained and the failure is reported, without
re-registering over that evidence. Phone announcement failures report through
the connection/sync state and device log: the sync notice says the phone could
not confirm the Mac heard it, and Diagnostics lists the original cause.

Ordinary notifications use the keyless `NANotification.visible` CloudKit query
subscription, with title/body built from the record even when iOS cannot run
the app. No Apple developer account or provider key is required on the user's
Mac. The CloudKit subscription supplies the only alert presentation path.
The bridge marks a verified notification for this phone as handled once the
signed receipt is accepted or a possible submission is durably recorded in the
action ledger. The phone keeps failed handoffs for retry during full receive
drains, with the same receipt identity for each phone and event.
Matters addressed to the user go to the paired phone, their originating
Telegram or Slack thread when return is allowed and the destination is known, and
the Mac while the user is at it. With no paired phone, the Mac keeps the matter
even while the user is away. Unreadable pairing keeps the phone destination.
Importance governs quiet-hours holding. The router retains a due
informational notice or approval through quiet hours and releases it when they
end; adverse notices bypass that hold. A held phone call succeeds as recorded
work without claiming a phone publication or display. Its receipt names the
policy's quiet end and warns against a duplicate send;
[held delivery](INTERNAL_WORKINGS.md) owns the result and restart contract.
Delivery readouts name each destination, so a Mac banner or thread acceptance
never proves phone receipt. Explicit
phone-pinned calls still go only to the phone. Their quiet-hours exception
requires the user's own Mac act with positive local provenance, or an actual
nonempty current request in a verified direct conversation with the user. The
request's origin must be verified at ingress by a paired-phone signature or a
matching verified Telegram sender ID. A peer call or missing proof keeps the hold
([reaching the user](INTERNAL_WORKINGS.md)).
Recovered interaction cards use that same phone-pinned ledger path. Approval
alerts keep the chat-tool or live ACP origin, so Slack receives them in the
asking thread. In Telegram the thread door is the filer's single approval
prompt, settled from its saved per-chat receipt. The prompt in an asking
Telegram turn goes immediately because the user is already talking to the agent.
Its phone alert still follows the router's quiet-hours policy. A failed approval
inbox-card write owes repair without withholding the approval's alert.
The visible subscription requires the already-indexed `direction == mac2ios`,
excluding presence records, which have no direction or alert envelope.
Pairing/access pages and notification readiness use checked pairing authority:
a paired installation is ready through iCloud without direct APNS configuration.
Readiness does not prove delivery or display; unreadable pairing stays unavailable.
Requested results ([when and what they say](EXPERIENCE.md#a-result-notice-is-for-a-result)) are ordinary alerts: the same `NANotification` record and visible subscription, shown
when the Mac publishes them, never held for the app's next wake. Chat, pairing and status subscriptions
remain silent. If a Mac has optional provider credentials, direct APNS only
wakes sync with `nativeAgentWake: notification`; no config
is normal and is not an error.
An APNS or subscription failure never selects another visible mechanism.
Chat and visible-alert registrations are independent and name their own failures;
incoming chat readiness reports only chat registration. Ordinary alerts use the
system interruption level; the router marks a failed matter `urgent` in its
`userInfo`, which the visible CloudKit alert does not consume; adverse
importance bypasses the Mac's quiet-hours hold, while iPhone Focus still applies.
The Mac retains each immutable publication before sending, so retries preserve
its original signed timestamp and content. Unreadable or conflicting publication
state leaves the retained bytes intact and reports unknown delivery with the
localized error description. A retry must match the retained publication it
sends. A send whose server acceptance is unknown leaves the delivery prediction
open.
Delivery receipts name the published record and optional wake; a signed phone
receipt confirms record receipt, not a banner. Ordinary alert publication
requires CloudKit.
The body's delivery belief uses the live kernel's publication-failure and signed
receipt prediction; optional APNS history cannot judge keyless notification health.
A signed receipt older than 36 hours remains delivery history. At the time of a
body read, expiry clears the Notifications health label to Unknown and posture
calls for a fresh receipt. Older saved health flags load as continuity data.
Current delivery claims require dated evidence.
Unknown evidence clears the optional `notificationPathHealthy` projection to
unknown; peer reachability cannot establish notification health. The shared
`OrganismLivingBodyFile` omits that Boolean when unknown.
See [phone alerts](apns-push.md) for the subscription contract and optional
private APNS configuration.

In the foreground, a reply for the conversation currently visible in Chat
suppresses its system banner and sound even if its chat record has not arrived
yet. Replies to other conversations keep their alerts. A notification must name
its session; a first reply may additionally match its exact pending correlation
while the visible conversation awaits its new session. Missing session identity
does not suppress an alert.

The phone clears a delivered Inbox or approval alert when the matching Mac
record confirms the item was read or put away, or the approval was decided or
expired. An alert stays available if its item is absent from the bounded reading
or the alert carries no item identity.

Notification taps save a destination that ContentView opens once, including on
cold launch. Chat opens the conversation named in the alert. A Desk alert
opens the Desk page, where the user can open the task.
Notification Reply verifies the alert's signed envelope against the current Mac
pairing before opening the conversation and attempting to queue text. See
[Siri and notification actions](siri-notification-actions.md#iphone-and-ipad).

Mac and phone toasts use NativeAgentShared's `SystemToastCenter`, with separate
queue instances and platform rendering. Replacing an ID cancels its prior timer;
invalid durations replace the Mac notice with a sticky error and leave the phone
notice sticky. Severity defaults are 3/5/8/3 seconds.
Mac body toasts use those defaults; the window mirrors their IDs and removals
without its own expiry. Turn activity notices stay in the turn's lifecycle
presentation. Mac toast capsules share a glass container and keep their individual outlines in one vertical stack.

## Source map

| Area | Owner |
|---|---|
| Shared transport and wire format | `Modules/NativeAgentShared/Sources/NativeAgentShared/DeviceSyncTransport.swift` |
| CloudKit transport/preflight | `CloudKitDeviceTransport.swift`, `DeviceCloudKitPreflight.swift` in the same shared directory |
| Mac chat bridge | `Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/iCloud/iCloudBridge.swift` |
| Mac pairing, snapshots and actions | `Modules/NativeAgentCore/Sources/BodyRuntime/DeviceSync/` |
| iOS admission/delivery and CloudKit | `iOS/NativeAgentMobile/Sources/Sync/iCloud/iCloudBridge.swift`, `iCloudBridge+CloudKit.swift` |
| iOS snapshot/action engine | `iOS/NativeAgentMobile/Sources/iCloudSyncEngine+*.swift` |
| iOS chat and share import | `iOS/NativeAgentMobile/Sources/ChatStore+*.swift` |
| Voice-note capture and recognition | `VoiceInputController.swift`, `MobileSpeechAnalyzer.swift`, `ComposerVoiceMicrophone.swift` in iOS Sources |
| Hands-free talk and voice | `TalkModeController.swift`, `MobileTalkAudio.swift`, `TalkModeView.swift`, `ChatStore+ReplyObservation.swift`; `LiveActivityShared/PhoneTalkAttributes.swift`, `LiveActivity/PhoneTalkWidget.swift`, `ControlSupport/MobileTalkRoute.swift` under iOS; `ProviderRouting/MultimodalTTS/MultimodalTTS+VoiceSelection.swift` owns Mac voice identity |
| Shared voice-note presentation | `Modules/NativeAgentShared/Sources/NativeAgentShared/Transcript/VoiceNoteBubble.swift`; phone `MobileTranscriptAttachments.swift`, Mac `Sources/NativeAgentFace/Transcript/TranscriptAttachmentViews.swift` |
| Phone senses, setup and preferences | `iOS/NativeAgentMobile/Sources/PhoneSenses/PhonePlaces.swift`, `PhoneSenses.swift`, `PhoneBodyReadings.swift`; shared `PhonePlaceEvent.swift`, `PhoneSenseEvent.swift`; `BodyRuntime/PhoneSync/PhoneSensesGuide.swift` reads setup and exact steps on the pairing page |
| Evidence of user presence at the Mac | `MacNerves/MacPerception/PersonPresence.swift`; `PersistenceCore/DeviceSyncState/PhoneSenseHistory.swift`, `PhonePlaceHistory` in `PersistenceCore.swift`; admission in `BodyRuntime/DeviceSync/ICloudReceiving.swift` |
`SharedChatInbox` hands items from the Share sheet to Chat.
[Share extension](ios-sharing.md)

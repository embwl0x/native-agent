# NativeAgent mobile companion

Take your conversation with you on iPhone or iPad. Keep NativeAgent open on an awake,
online Mac for new answers and actions. [Chat sync can begin before you choose Pair](ios-device-pairing.md#connect).
See [Device sync](device-sync.md) for the records and code behind it.

## What the mobile app exposes

Swipe right to open the drawer, or left if your device language reads right to left.
**What I made** beside **Recent things** opens the Mac’s list. On the table, **Details**
opens one task. The agent’s name and Settings sit beside Search. Pull down to return.
On iPad the drawer stays open when
there’s room beside the conversation. [Keyboard shortcuts](WHERE_THINGS_ARE.md#iphone-and-ipad)

**Find a message.** Search at the bottom of the drawer works offline on messages,
cards, saved views and attachment names already on your phone. A match opens over the
chat so you can go back to your place. If search couldn’t read everything, it says so.
A file can appear by name while its contents are still in iCloud.

**Pick up where you left off.** The phone opens the conversation it has saved and
catches up with iCloud. It follows the Mac’s choice after a reply, draft, queued send,
open voice line or jump is out of the way. A conversation you choose here stays put.
You return to the first unread answer. If you’re partway through a reply,
following a link or reading with VoiceOver, you keep your place. Scroll for older
messages or tap **Latest** to go back to the live end. Sending takes you there too.

Your pinned chats follow the Mac’s [synced conversation list](device-sync.md#one-conversation-everywhere).

**Send and Stop.** After you send, the arrow dims until you have another draft.
**Stop** appears between Voice and Send while there’s work to stop. At larger text
sizes the field moves above the keys and scrolls together with the card.

**What waits for you.** Answer Inbox questions above the composer, one at a time.
A card tells you when a choice needs the Mac. Open the question or press **Next**
to bring VoiceOver to it. Once you’ve answered, the conversation keeps the result.

**Open a file.** A file already in iCloud can open while your Mac sleeps. A version
from Make may need the Mac and may come as a smaller copy. Recent files can open
offline. [Storage and cleanup](data-bounds.md#iphone-ipad-and-icloud)

Tap a picture or movie to open it on its own. Text and Markdown open with Find and
Copy. Other files can open in Quick Look. Share the copy on screen or mark a moment
in a movie and ask about it. Tap the line on your question to return to that version
and time. Sending the question as new to another Mac leaves the mark behind.

In a reply or its full-size sheet, tap a bar or its table cell to inspect the printed value.
**Ask about this** puts that cell above the draft, with its source conversation, message, table,
row and column. VoiceOver offers the same action. A chart in a saved view gives the reading as
drawn at that showing. Inspecting a value leaves the keyboard closed. The phone sends the reading
with the question. The Mac checks the exact cell against the saved or still growing table before
quoting it. If the Mac cannot read the source, the question goes on with that fact in place of the value.

Slide an underlined quantity in an [exact answer](ONE_DOOR.md#say) even with the Mac asleep.
VoiceOver can adjust it or jump by **Next change** and hear both cases. **Ask about this** holds
the change for a question. The Mac checks it against the saved answer when the question arrives.

**Read drawing** opens a saved drawing's groups in order with full labels at your text size.
Choosing a name leaves the draft alone. **Ask about this** attaches the named mark to that
conversation's draft by message and showing. The Mac checks the mark on that showing at Send.

**Open your agent’s page** for Memories, Personality, Dreams, Capabilities, Helpers,
Connectors, Trust, Providers and pages your agent made. **How I work** includes
**Knowledge Graph**, **Turn Inspector**, **Mac Tools** and **Diagnostics**.
Opening or refreshing Providers asks the Mac for [current usage](SETTINGS.md#mac--control--providers).
Swipe or long press a row for actions. Links that only open on the Mac appear as text.
**Mac Tools** can send a Mac notification, search with Spotlight or change volume
when Trust allows it. [Phone settings](SETTINGS.md#iphone--settings)

## One conversation, everywhere

You can read already synced conversations offline. Some long messages show an
excerpt. Open **The whole message.txt** while connected if you need the rest.
A promised answer returns to the chat where you asked. The phone fetches
that conversation from iCloud. [How a message travels](device-sync.md#one-conversation-everywhere)

Use Photos, Camera or Files in Chat. Choose nonempty files up to 10 MB each. If only some
items open, your draft keeps those and tells you what’s missing. A folder shared
on the Mac appears by name. Your agent uses it there. For another app’s Share
sheet, check [what you can send](ios-sharing.md#limits).

### A message on its way

Find a new chat you haven’t sent yet under **Draft** in Conversations. Files you choose
stay with that draft even if you switch chats. If you already sent it or changed pairing,
the phone explains why it couldn’t add the file.

When you send, the agent can tell which reply is newest on screen, even as it
grows. A saved excerpt doesn’t count. If an action was still on screen,
look under your message for what changed, what never started or what’s uncertain.
Mail accepting a message doesn’t confirm delivery.

Messages in a chat leave in order. You can keep writing while your agent answers.
A waiting message sits above the composer as **Next** and joins the chat once, when its
turn comes. Choose **Add to this answer** to send
your words now, or **Send now** for a message with a file or something selected.
**Remove** takes back a waiting message. **Stop** also targets the work immediately,
even during upload. Both stay visible while saving. If saving fails, choose **Retry save**
before closing the app.

**Answer again** asks the Mac to reuse the latest answer’s question, additions and files.
A separate update has no retry. The Mac checks the exchange again before starting.

<a id="transport-architecture"></a>
## If your chat won’t reconnect

Chat and **Settings → Connection** show the same next step. **Mac last seen**
shows when the phone last heard from the Mac. A gap alone can’t tell you if the
Mac is asleep or needs an update.

1. Check the message holding up delivery. Leave it in place. Resolve any iCloud
   sign-in or storage warning and use **Retry send** if offered.
2. If iCloud can’t find the chat, open NativeAgent on the awake, online Mac.
   **Get the Mac update** opens the Mac release page. [Upgrade notes](release-notes/0.6.37.md#updating-from-0636)
3. If the chat is still missing, check [pairing and repair](ios-device-pairing.md#repair-connection).
   **Diagnostics** lists the last eight messages. [How the connection works](device-sync.md#transport-architecture)

**Changing Macs?** Look for **Saved from an earlier pairing**. Copy unfinished text or
send a waiting message as new. If the pairing or chat changes while the phone reads
the files, it leaves the message unsent. [Move to another Mac](ios-device-pairing.md#move-to-another-mac)

<a id="remote-actions-and-snapshots"></a>
## Working with Mac pages

The phone shows the pages it has while updates arrive. Refresh checks iCloud.
If a page stays damaged, ask your agent on the Mac to repair iCloud delivery and
check the page again. If a decision has no confirmed outcome, check the original
on your Mac before repeating it. Enter protected credentials on the Mac.
[How the Mac checks actions](device-sync.md#remote-actions-and-snapshots)

Use touch, Pencil, VoiceOver or a keyboard on **Table**. If someone changes the
words you started with, your draft stays on the phone. **Resume waiting** checks
your original request. **Check table** compares an uncertain edit with the saved
drawing. **Show all** brings the whole table back into view.

### A conversation with another agent

Open a contact’s thread to see the status below each message. **Check** asks
the Mac what happened without sending again. If the thread won’t refresh,
check it on the Mac before sending another copy.

## The voice key

The first press asks for speech recognition and microphone access. Your draft stays
in place. Once you allow both, press again. With VoiceOver, choose **Say one message**
on the voice key or a saved reply, then **Finish talking** to send. On a reply,
the question includes that answer. Double-tap the voice key to keep talking.

- **Tap** to keep talking. Each pause sends your words and the next tap finishes.
  A press shorter than 0.35 seconds counts as a tap.
- **Hold** after setup for one question. Release to send.
- **Slide away** more than 70 points during a hold to cancel.

While your agent answers aloud, the key shows a speaker. **Tap** once to silence the
answer and close the microphone, even between sentences. The answer stays in Chat.
**Hold** to ask the next thing. Sound stops at touch and a closed mic opens after 0.35 seconds.

The phone gives a haptic signal when capture starts. It can buffer up to two minutes of
sound while on-device recognition gets ready. A new language may need a download.
The phone sends words and doubts about untouched speech. It keeps no recording.

**What goes with your voice.** In Chat, your first spoken message includes your draft
and its attachments. **Reply** includes a whole answer. **Reply to selection** includes
the passage you selected. Your Mac checks it before quoting. If the words changed,
your agent tells you. Starting Talk outside Chat leaves your draft in place.
The phone takes the reply and action in sight at speech onset, or at release if recognition comes later.
For words kept unsent, it uses what’s in sight when you tap **Send**.

Cancelling or saying nothing gives your draft back. If interrupted, your first words
keep the draft, selection and files together above the composer, in their original chat
and pairing. Later typing stays separate.

**Sounds on an open line.** A soft tick means you can speak. The send sound means
your phone saved your words. A higher tick means your Mac took the question, unless
the answer is already coming. A lower tick means the answer and playback have ended.
A single hold gives you just the send sound and the spoken reply.

You can still read Chat and answer cards. Sound pauses playback. With no words, the
sentence starts again. Ask a quick question during a finished reply and your agent can
answer, then pick up at the first unfinished sentence. Ask to stop or change subjects
to leave it there. If you join work underway, you hear the next part.

**If playback stops early**, your next message in that conversation can include the last
phrase played and whether you interrupted. Finishing the answer first clears that marker.
A call, Siri, unplugging headphones, changing chats or leaving the app during a hold can
interrupt the line. Check above the composer for unsent words to edit, send or discard.
On iOS 27, **Listening paused** means the line can return after a call if iOS recommends it.
Tap **Turn voice off** to prevent that. Changing chats or losing the Live Activity cancels
the return. Without that control, or on iOS 26, press again to listen.

Your phone reads replies a sentence at a time. If queued words change or the reply
fails, playback stops and the phone tells you why. It uses the voice selected on your
Mac at the best quality available on this phone. If that voice is missing, replies stay
in Chat. Download it in **Settings → Accessibility → Read & Speak → Voices**, or
select an installed voice on the Mac and sync again. Ask your agent to turn on
**Quiet mode** to silence speech and cues while keeping listening available.

With the microphone closed, the phone releases audio between sounds, even while
saving or waiting. Reconnecting won’t reopen a closed line.

Starting Talk **from the Action button, Control Center or the Lock Screen** requires a Live
Activity even if the app is in front. On a locked phone iOS asks for Face ID or the passcode first.
If the activity cannot start, your agent says why and the microphone stays closed. If iOS requires
the app in front for the microphone, the same press can continue there. The activity says **Opening**
until capture starts. The clock counts from that take's start. No spoken words appear on the activity.
If the activity disappears, recording from that outside press stops and any recognized words still
unsent stay in Chat with the reason.

In Chat, the phone also requests an activity for open listening or a spoken reply.
Use **Finish talking** to send and close the mic. During the answer, **Turn voice off**
silences it and closes the mic. Pressing the control again does the same as the key.
Tap the activity to return to Chat. Its button acts only on the take and question shown.
The activity renews each minute. After two minutes without an update it asks the user to check the app.

**Diagnostics** shows timings for the last 20 spoken messages without words or audio.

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
beside **Read aloud** finds the first unfinished sentence in that pairing, chat and reply.
It skips sentences already heard, even across gaps. The phone checks the words against
the place it saved locally. Only hearing the whole reply clears it.

## What the agent is working on

If the phone goes five minutes without news of a run, the light stops and Chat shows
**Last heard from your Mac at** with the time. The partial answer stays. **Stop**
targets just the work shown when you tapped. Check the Mac if you lose contact.

The line under your message shows when the Mac heard you, what your agent is doing
and whether it’s waiting for you. It clears as the reply begins. The app icon keeps
the last confirmed count until the Mac sends another one or you change Macs.

## One glance

Add the widget to your Home Screen, Lock Screen or StandBy. It shows a question,
a promise due or a result you haven’t seen. It shows the kind of update and how old
it is, keeping the words private. Tap to open that item or answer. At rest it shows
when your device last heard from the Mac and opens Inbox.

## Where the user is

**Settings → Places** lets you save a place and turn on arrival and departure reports.
These share the place name and event. Monitoring needs Always and Precise Location.
The first reading inside says you’re there. An arrival needs a previous reading outside.
**Location** is a separate choice in **Settings → Phone senses**. Turn on only the
readings you want to share. Check access beside each switch.

The phone checks when you open the app or send a message, and when iOS wakes it for
a saved place, movement of about 500 m or a notification. A reading can be hours old.
Look for **Last I heard** on the Mac.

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
| Location | Last known latitude, longitude and accuracy as reported by the phone for the paired Mac to read, and where a photo you choose was taken, which goes with the photo |

When you send a message, that phone’s enabled readings under 15 minutes old can go to your
AI provider. Location is excluded from that automatic set. Your agent can still look
up the last location and [saved readings](data-bounds.md#iphone-ipad-and-icloud).
Turning off a reading stops new reports. Earlier reports can remain. **Last checked**
and **last changed** are separate. Checking doesn’t make an old reading current.
[Privacy](../PRIVACY.md#optional-phone-readings) · [How your agent interprets readings](device-sync.md#requests-and-phone-readings)

### What the agent asks of the phone

Your agent can ask for a photo or your current location. The request explains why
and waits above the composer until you answer or your agent withdraws it. With
alerts off or during quiet hours, check Chat. You can say no. If the phone needs
permission, it asks there.

A chosen photo keeps the capture time supplied by Photos and, with the Location sense on, the
place supplied with it. The phone sends a JPEG up to 1,280 pixels on its longer side and 450,000
bytes. A photo that exceeds the byte limit leaves the ask open for another choice.

Your agent can read saved place names and switches, even disabled ones. Turning on
a sense or reports for a place asks you on the phone. You add and delete places on
the phone and approve pairing on the Mac. [Phone requests and controls](device-sync.md#requests-and-phone-readings)

## Notifications

Tap an alert to open its item. If the phone still needs the destination, it keeps
the tap until it can check the alert. If an Inbox item seems to have disappeared while a page won’t load,
check the Mac before assuming it’s gone. [Phone alerts](apns-push.md) ·
[Siri and notification actions](siri-notification-actions.md#iphone-and-ipad)

<a id="source-map"></a>

See [Device sync](device-sync.md#source-map) for the code behind the Mac, phone and extensions.

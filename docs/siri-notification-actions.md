# Siri and notification actions

The ways to reach the Mac agent from Siri, Shortcuts or a notification, and where each reply and
decision goes. [Phone alerts](apns-push.md)

## Siri on Mac

`NativeAgentShortcuts` offers **Ask Your Agent**, Status, Doctor, Approvals, Query Memory, Remember,
and Pending Proposals. `ResidentAgentEntity` supplies the agent's name. Say "Ask [name] in
NativeAgent," "Tell NativeAgent's [name]," or "Ask my agent in NativeAgent," and give Siri the
message when prompted.

`AskResidentAgentIntent` goes on in the conversation the user is in, or starts one when there is
none, and waits for the reply. If which conversation that is cannot be read, it fails and sends
nothing. **Files** is optional: the listed types and a 10 MB limit, checked before the bytes, and
a file it can't take fails the action with why. Approvals opens what waits on the user and returns
the number. Create NativeAgent Desk Task returns the item with its ID and title. Pending Proposals
says how many and returns the text. An action that runs without opening the app opens no window,
also when it is what starts the app (`ApplicationLifetime.startsQuietly`). Query Memory and Remember
enter chat the same way. All of it carries the origin `intent:chat` through the turn's authority
checks. [Turn admission](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) · [Authority and
receipts](ONE_DOOR.md#authority-and-receipts)

## iPhone and iPad

`NativeAgentMobileShortcuts` offers these actions.

| Shortcut | What it does |
| --- | --- |
| Ask Your Agent | `MobileAskIntent` writes the message into our conversation and waits for the answer to that message, by its name. |
| Approve | `MobileApproveIntent` lists the pending requests that may be answered away from the Mac, confirms, and submits the synced Inbox row's own call. |
| Status | `MobileStatusIntent` reads the synced status. |
| Talk | `VoicePressIntent` starts [the voice line](mobile_companion.md#the-voice-key) from the Action button, Control Center or the Lock Screen only with a Live Activity. A second press finishes talking and keeps the activity through the spoken reply. Without a pairing it opens pairing and says so. |

All four declare authentication, so on a locked phone iOS asks for Face ID or the passcode first,
and all four use the current pairing. Ask holds its pairing until the answer: a changed pairing, a
message taken out of the conversation, or an answer that ended early or failed ends it in words,
with what had arrived. While the phone has not yet read which conversation is ours, it says so and
sends nothing. The Approve picker works with no open app: it asks the Mac for fresh pages, waits for
them and takes its rows from a checked read. With the Mac out of reach it stays empty until iOS ends
the wait. A failed read makes the picker unavailable, even after an earlier empty list.
The picker and the decision both require a request the Mac allows the phone to answer.
The phone checks the pairing again after confirmation and before sending the decision.

A phone alert keeps the words [inside the app](apns-push.md#one-renderer-per-event).

- **A tap** on a single answer brings that answer into view and briefly highlights it, with newer
  messages below. A digest opens Inbox. An older answer alert opens its conversation. Opening
  alone says nothing about which answers the user saw.
- **A request** opens its Inbox card, where the user can read the details and choose **Approve**
  or **Decline** when available. The plain alert itself offers no decision. For an already delivered
  alert with decision buttons, `MobileNotificationActions` checks the signed letter, current pairing,
  request ID and fingerprint of what was shown. The Mac compares the fingerprint as it saves the
  decision. A changed request returns `request_changed`.
- **Reply** requires authentication and leaves the current app in front. It neither selects a
  conversation nor saves a destination for later. The phone checks the signed letter and pairing
  and holds the answer it names in that conversation. Without a message ID it replies to the
  conversation alone. `ChatStore+KeptReplies` keeps the words until the saved chat holds them.
  The notification callback waits for the queue's first send attempt. If the reply is still waiting,
  a plain notice points to Chat. An unchecked reply stays unsent for the user to review.

## Mac notification actions

`NativeAgentNotificationActions` registers **Approve**, **Decline** and **Reply**, all behind
authentication. Approve and Decline bring the app forward, Reply does not. A banner tap opens what
the banner announced (`Response.destination`), whether or not the window is up: a result's banner
opens its conversation at that message, and a banner without a place of its own opens Chat.

`NativeAgentEngine.handleNotificationAction` rereads the pending approval and hands
`ApprovalDecisionAction` the fingerprint the banner carried (`ShownRequest`), compared as the
decision is saved; a request that changed, or a banner without a fingerprint, opens the request and
decides nothing.

Reply goes to the conversation named by the banner. A named message is in
hand, looked up in that conversation just as for
a phone reply. A missing message contributes no quotation. A banner without a named message
quotes the notice. Only a notice with no conversation starts a new one.
`BannerReplies` keeps the words before handing them to the window in order. It skips a reply
already saved in the conversation. If the conversation is gone or archived, the Mac keeps the
reply unsent with the reason and shows a notice without the words. One the window has but could not send stays in the conversation with why, **Send again**,
**Edit** and **Remove**, across a restart too. When the window is the one macOS tells, it keeps the
words itself until the body has them (`NotificationAnswers`). [Experience and
delivery](EXPERIENCE.md#delivery-and-face)

A notification the agent posts through Mac Control reports an unknown outcome when macOS took the
banner but its receipt could not be settled, or when cancellation came first. The operation keeps
the notification's ID, and a later check reads it without posting the banner again.

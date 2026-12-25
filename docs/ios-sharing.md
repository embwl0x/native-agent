# iOS Share extension

Share text, a link, a picture or any file to the agent from any app. It goes when the user taps
**Send**, without opening NativeAgent.

Choose **Share to NativeAgent** in the source app, add an optional note, and tap **Send**. The sheet
uses the paired agent's name, needs the pairing, and names the conversation open in the companion,
which is where the item goes.

## How it goes

`ShareSending` signs the message once, with the pairing key `SharedPairingKey` keeps in the shared
Keychain group, and `SharedChatInbox` writes that signed message to a file under `ChatShareInbox/`
in the App Group before anything is sent. The extension then writes it into the conversation's zone
with `UserPen`, the pen the app uses, and removes the file. The message's ID is the share's UUID, so
the same file again is the same message. What the user typed is the message's `text`; what they
shared is its own signed field, `handed`, so shared words are never read as the user's. The signed
metadata says the message is a share (`BridgeMessage.isShare`), so a long text that goes as a file
is known for one too.

If iCloud cannot be reached, or the sheet is closed early, the file stays and the sheet says it
waits. The app sends it by itself the next time it is awake, in the line of the conversation it was
shared to, and looks for one the extension had signed in iCloud before it goes again. When the
extension cannot read the key, the app uses the phone’s Chat choices when it queues the unsigned
item and signs it before sending. An already signed message keeps its original choices.

An unsigned item whose conversation cannot be found waits in the open one, says so, and goes only on
a tap. An item from an earlier pairing waits as a message for that pairing. `SharedChatInbox` moves
an unreadable item intact to `ChatShareInbox/Unreadable` and one without a saved pairing to
`ChatShareInbox/Unbound`, and says so.

## Limits

| Limit | Value |
| --- | --- |
| Items per share, text and URLs included | 4 |
| Shares waiting to go | 20 |
| Text and note together | 64 KiB UTF-8 |
| Each attachment | The chat's own per-file limit, 10 MB |

`MobileChatAttachmentPreparation` draws a picture as large as current models take in whole. Each
keeps when it was taken, and where only while the Location sense is on, which the app tells the
sheet through the App Group (`SharedChatInbox.sharesPicturePlace`). A folder is not a file and does
not go. What is too large says so before anything is kept.

## Signing

`iOS/NativeAgentMobile/Config/CanonicalIdentifiers.xcconfig` declares the app, Share extension and
App Group IDs. Both targets need that group, and the Share App ID needs iCloud with the app's
CloudKit container, since the Share entitlements request both. The mobile project embeds
`NativeAgentShare.appex`. [Archive and submission](app_store_submission.md#archive-and-submission)

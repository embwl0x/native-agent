# iOS Share extension

You can send text, links, pictures and files to your agent without opening NativeAgent.

Choose **Share to NativeAgent**, add an optional note and tap **Send**. The sheet requires pairing
and shows the agent’s name and the open conversation.

## How it goes

During **Saving**, `ShareSending` signs with the shared Keychain key and `SharedChatInbox` saves the
message under `ChatShareInbox/` in the App Group. **Done** is then available. The extension writes it to the zone
through `UserPen`, then removes the file. The share’s UUID identifies the message throughout.
The note is `text`. Shared words stay separate in `handed`. `BridgeMessage.isShare` identifies
the share even when long text becomes a file.

If the sheet closes early or iCloud is unavailable, open NativeAgent and check the destination.
The app imports one share at a time in creation order and checks iCloud before resending.
Signed shares keep their destination and Chat choices
even if you switch chats. If the sheet couldn’t read the key, the app resolves the destination
and Chat choices at transfer and signs before sending.

An unsigned item whose conversation cannot be found waits in the open one, says so, and goes only on
a tap. An item from an earlier pairing waits as a message for that pairing. `SharedChatInbox` moves
an unreadable item intact to `ChatShareInbox/Unreadable` and one without a saved pairing to
`ChatShareInbox/Unbound`, and says so.

## Limits

| Limit | Value |
| --- | --- |
| Items per share, text and URLs included | 4 |
| Shares waiting to go | 20 |
| Trimmed note plus original text and links, joined with blank lines | Up to 64 KiB of UTF-8 together before conversion. Shared text over 16,000 characters becomes `Shared text.txt`. |
| Each attachment | A nonempty file up to 10 MB |

`MobileChatAttachmentPreparation` draws a picture as large as current models take in whole. Each
keeps when it was taken, and where only while the Location sense is on, which the app tells the
sheet through the App Group (`SharedChatInbox.sharesPicturePlace`). A folder is not a file and does
not go. What is too large says so before anything is kept.

## Signing

`iOS/NativeAgentMobile/Config/CanonicalIdentifiers.xcconfig` declares the app, Share extension and
App Group IDs. Both targets need that group, and the Share App ID needs iCloud with the app's
CloudKit container, since the Share entitlements request both. The mobile project embeds
`NativeAgentShare.appex`. [Archive and submission](app_store_submission.md#archive-and-submission)

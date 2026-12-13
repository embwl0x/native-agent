# iOS Share extension

Share text, a URL, an image, or a PDF into the phone's Chat queue.
`ShareViewController` presents the sheet, `SharedChatInbox` owns the local
handoff, and `ChatStore` imports it.

Choose **Share to NativeAgent** in the source app. Add an optional note, tap
**Save**, then **Done**, and open NativeAgent. The sheet uses the paired
agent's cached name when available and requires the cached pairing fingerprint
to save. The companion opens Chat and imports the item into the selected
conversation's durable queue. A paused queue stays paused.

## Storage and limits

`SharedChatInbox` writes an atomic file under `ChatShareInbox/` in the
shared App Group. The phone app handles transport after it imports the file.
`ChatStore` retains the share UUID and pairing in the queued send and
saves a versioned acceptance receipt after confirming that the queue
checkpoint contains the send. `SharedChatInbox` retires the transferred file
after that receipt is saved. An older receipt needs a matching queued send
for the original pairing before the file can be retired. If the queue lacks
that send, the app reports the unconfirmed handoff and leaves the file waiting.
`SharedChatInbox` moves an
unreadable handoff intact to `ChatShareInbox/Unreadable` and a handoff
missing a saved pairing to `ChatShareInbox/Unbound`, and reports the outcome.
A full queue leaves the handoff waiting. The importer retries when space opens.

| Limit | Value |
| --- | --- |
| Incoming item providers per share, including text and URLs | 4 |
| Waiting handoffs | 20 |
| Combined text and note | 64 KiB UTF-8 |
| Encoded envelope | Shared bridge budget, with 16 KiB reserved for send metadata |

`MobileChatAttachmentPreparation` prepares JPEGs with a longest side of
at most 1,400 pixels. Attachments obey the shared chat per-file limit.
Oversized PDFs or envelopes surface an error before Save succeeds.
[Mobile transport](mobile_companion.md#transport-architecture)

## Signing and installed check

`iOS/NativeAgentMobile/Config/CanonicalIdentifiers.xcconfig` declares the app,
Share extension, and App Group IDs. Provision both targets for that group.
The Share target's entitlement requests the App Group, and the mobile project
embeds `NativeAgentShare.appex`. [iOS archive workflow](app_store_submission.md#archive-and-submission)

On the installed companion, save one Safari URL with a note and open
NativeAgent. Look for both in the queued message, then confirm that pairing
delivers it to the selected conversation. The handoff confirms local Save.

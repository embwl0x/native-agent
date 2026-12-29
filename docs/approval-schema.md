# Approval action schema

How a tap or a message reaches the approval the Mac owns, how a phone's action is authenticated, and which receipt proves the
decision or the effect.

## Inbox action envelope (iOS → Mac)

`iCloudSyncEngine` sends an `InboxAction` inside a CloudKit `BridgeMessage` whose sender is `ios`, kind is `icloud_action` and `actionId`
equals the inner `msgId`:

```json
{
  "msgId": "<UUID>",
  "clientId": "<device public-key SHA-256 hex>",
  "action": "faceAction",
  "payload": {
    "page": "inbox", "row": "<approval-id>", "action": "approve",
    "answers": "true", "operation": "<UUID>",
    "expectedCall": "<drawn PartFace.Call as JSON text>"
  },
  "createdAt": "<ISO-8601 timestamp>",
  "protocolVersion": 2,
  "transactionId": "<UUID>",
  "devicePublicKey": "<base64 Ed25519 public key>",
  "deviceSignature": "<base64 Ed25519 signature>",
  "signature": "<HMAC-SHA256 hex>"
}
```

`InboxActionFileBoundary` requires canonical UUIDs for the message and the transaction; without a transaction ID the message ID stands in.
`MacSyncEngine` checks the inner HMAC before it looks at any transaction. A new action must be at most 24 hours old and 15 minutes ahead by
the outer timestamp. A kept identity is bound to the message ID and body digest: a conflict or an unreadable record refuses, a matching
completed one returns its kept answer without acting again, and one dispatched without a kept outcome is unknown and never replayed.

### HMAC signing input format

The inner HMAC is HMAC-SHA256 over the sorted-key JSON without `signature`, as hex in either case. `DeviceApprovalSignature` checks the
phone's Ed25519 signature over the sorted JSON without both signature fields; the fingerprint of the public key is the device ID.
`BridgeMessage` signs the outer envelope. `PairedPhoneStore` decides whether the phone is authorized; a signed `pairDevice` that waits for the
user returns `status: pending` ([pairing](ios-device-pairing.md)).

## Action names

An approval is decided through `faceAction`, the same act as any drawn lever: `page`, `row` and `action` name it.
`MacSyncActionRouter` requires `answers: "true"`, a decodable `expectedCall` and an operation UUID; `undoOf` is a UUID and `values` a JSON
object of form fields. The act runs only while its row still offers that call
([remote actions](device-sync.md#remote-actions-and-snapshots)). `InboxActionVocabulary.ApprovalAction` holds the choices of an approval
for the Mac, the phone, routing and dispatch.

## One approval, one asking

An approval is one asking, in the words the user reads, and at most one held call waits on it. A new asking files its own. A pending one
that reads the same and whose asker is gone gives way to it in the same write: cancelled, with `replacedBy`; what waited on it follows. One
whose asker still listens keeps its own. A press on an approval that gave way finds it answered and runs nothing.

`shownDigest` binds a press to the words shown and to the asking itself. `Experience.Face.shown` makes it with the words, and the Mac's banner and
the phone's signed letter carry it. `ApprovalInbox.resolve` checks a supplied fingerprint under the lock that writes the decision.
A plain phone alert opens the Inbox row for that request. Its decision buttons live on the card with the details.

The title names the agent on the other side, or nobody. `ApprovalWords` gives what the act is about first, then who it goes to, what it
says, and every other field. An agent's id reads as its name with the id beside it.

## An ask taken back

An ask that ends before the user answers is taken back, not declined: the agent withdraws its own (`ApprovalInbox.withdraw`), its held call or
conversation ends, or a relaunch finds that only an ended run could have acted on it. No clock decides it. The record stays, canceled, with
who took it back, and never reads as anybody's decision.

The queued steps and the rows that asked in each conversation (`approval_taken_back`) are cleared independently of Telegram.
No receipt or turn follows. An interrupted clearing is finished at the next launch.

## Resolution and execution

`ApprovalInbox` owns the record and `ApprovalExecution` resolves the exact row with its `ApprovalResolutionProvenance`.

The Telegram copy closes wherever the decision was made. As with interaction cards, the decision and the returned message number
can arrive in either order. The agent edits that message to the short decision, without buttons or slash instructions. Approval alone
says nothing about execution. Only a confirmed edit records `telegram_settled` against that receipt. On reconnect the agent checks
unsettled copies again. A failed edit is a Telegram delivery fault and never resends the question or repeats the action.

- **A tap** carries its verified door.
- **A message** can carry the user's decision, through the agent, only when it is the opening message of a local Mac conversation, a signed
  iPhone conversation or an allowlisted Telegram one, saved exactly, with no peer steering, hidden, resumed or joined words, and on a row not
  reserved for a tap. Inbox reads, approval decisions and automatic looks leave that authority open. Other calls close it
  (`CanonicalToolNameDispatcher`).
- **The effect** goes to its domain executor, an exact replay of the call, or the live call that waits. The
  [door's authority checks](ONE_DOOR.md#authority-and-receipts) apply again. A replay spends its approval once, durably, so an effect whose
  outcome was lost is never repeated.
- **A Desk click** runs inline. The filer checks the decision returned by the saved resolution. Only an approved click can run,
  under current Trust, with one execution owner and one receipt. If saving fails, the row offers **Save receipt** while the app runs.
  Leaving before saving loses the outcome.

[Stop](STOP.md) governs settlement after cancellation.

## Approval receipts

A `faceAction` answers with `status`, `effects` and a JSON `outcome`; a refused payload with `status`, `ok`, `code` and `message`.
`MacSyncEngine` signs the answer with the pairing HMAC and keeps it with the action in `asked/asked.sqlite` before it is published as
`icloud_action_response`.

`ContactThread` places a late receipt before newer rows or updates the one with the same approval ID; every other saved row keeps its bytes.

The asking conversation is owed a report. A join needs a completed answer. Only the reader's recorded end proves Stop.
An unconfirmed report or a Stop with an offered step leaves the handoff uncertain ([Desk](DESK.md)).
`ApprovalInbox` holds 300 records. It evicts the oldest settled ones, protects pending asks, receipts and reports,
and refuses a new ask if none can leave. `ForPerson` shows one [matter](EXPERIENCE.md) wherever owed.

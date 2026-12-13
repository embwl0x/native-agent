# Approval action schema

This answers how a user's tap or message reaches the Mac-owned approval, how a
phone action is authenticated, and which receipt proves the decision or effect.

## Inbox action envelope (iOS → Mac)

`iCloudSyncEngine` sends the shared `InboxAction` in a CloudKit `BridgeMessage`
whose sender is `ios`, kind is `icloud_action` and `actionId` matches the
inner `msgId`. The inner envelope carries `msgId`, `clientId`, `action`,
`payload` (string keys and values) and `createdAt`, with optional
`protocolVersion` and `transactionId` in the Codable schema. The phone sends
version 2 and a separate transaction UUID. It adds
`devicePublicKey`, `deviceSignature` and `signature` for normal signed
submission.

`InboxActionFileBoundary` checks canonical UUID syntax for the message and
transaction IDs before deriving filenames, preserves their spelling, and uses
the message ID when the transaction ID is absent. `MacSyncEngine` verifies the
inner HMAC before it consults any transaction state. It checks freshness for
new admission using the outer timestamp (at most 24 hours old and at most
15 minutes ahead) and requires readable inner `createdAt`. A retained
identity is bound to the message ID and inner body digest. A conflicting binding
or an unreadable record, including an unknown ledger state, refuses without replacement.
Retries keep the retained signed envelope. `MacSyncEngine` returns retained
evidence for a matching completed transaction even after the freshness window,
without dispatching again. A dispatched reservation without a retained
outcome yields unknown and cannot authorize replay of the effect.

### HMAC signing input format

`BridgeMessage` signs the outer transport envelope. Its inner action HMAC
uses HMAC-SHA256 over sorted-key JSON after removing only `signature`, and
accepts case-insensitive hex. `DeviceApprovalSignature` separately verifies
the phone's Ed25519 signature over sorted JSON with both signature fields
removed. Its public-key fingerprint is the device ID.
`PairedPhoneStore` checks the locally authorized phone identity. A signed
`pairDevice` request awaiting the user's approval returns `status: pending`,
`ok: false`, and a pairing instruction in `message`. Its `result_class: succeeded`
records receipt of the request. The phone waits for the Mac's acceptance. See
[iPhone approval pairing](ios-device-pairing.md) for the user flow.

## Action names

| Action | Payload |
|---|---|
| `faceAction` | Current Face path. `page`, `row`, and `action` identify the drawn lever. |
| `approveApproval`, `rejectApproval`, `cancelApproval` | Legacy decision by `approvalId` |
| `inboxAction` | Legacy action with `itemId` and `actionId` from the row |
| `interaction_action` | One sealed field bound to the action name and message ID. `action:"open"` with `itemID` returns `sessionID`. `NativeAgentEngine` handles `primary`, `decline` and `verify` with `sessionID`, `interactionID`, `revision` and optional `choice` or `scope`. |

`MacSyncActionRouter` sends approval levers to the Mac's decision owner.
Inbox approval rows route `approve`, `approve_task` and `reject` to that
same owner. `InboxActionVocabulary.ApprovalAction` supplies the IDs for
displayed approval choices, the Mac's Inbox action bindings, the iPhone's
confirmed approval shortcut, signed routing, authority checks and dispatch.
`deny` remains an alias for `reject`. Other actions go to the matter's
displayed lever or the inline-interaction owner.

The phone sends this inner `InboxAction` for a drawn approval.

```json
{
  "msgId": "<UUID>",
  "clientId": "<device public-key SHA-256 hex>",
  "action": "faceAction",
  "payload": {
    "page": "inbox", "row": "<approval-id>", "action": "approve",
    "answers": "true", "operation": "<UUID>",
    "expectedCall": "<drawn PartFace.Call as JSON text>",
    "expectedPageRevision": "<drawn revision>"
  },
  "createdAt": "<ISO-8601 timestamp>",
  "protocolVersion": 2,
  "transactionId": "<UUID>",
  "devicePublicKey": "<base64 Ed25519 public key>",
  "deviceSignature": "<base64 Ed25519 signature>",
  "signature": "<HMAC-SHA256 hex>"
}
```

`MacSyncActionRouter` requires `answers: "true"`, a decodable `expectedCall`
and an operation UUID for every `faceAction`. It checks `undoOf` as a UUID
when supplied and decodes `values` as a JSON object of named form fields.
[Phone Face revisions](mobile_companion.md#remote-actions-and-snapshots)
describes the publication check.

## Resolution and execution

`ApprovalInbox` owns the durable record.
`ApprovalExecution` resolves the exact row using
`ApprovalResolutionProvenance`. Taps carry their verified door. The agent
can carry the user's decision from an eligible opening message in a local
Mac conversation, a signed iPhone conversation or an allowlisted Telegram
conversation. `ApprovalExecution` checks the exact saved message and live turn,
rejects peer steering, hidden or resumed input, joined wording and rows
reserved for a user tap. `CanonicalToolNameDispatcher` allows prior Inbox
reads and approval decisions, including Inbox `archive`, `dismiss` and
`not_now`. Any other started call or missing call evidence closes message
authority. Telegram's eligible channel case is checked explicitly. A displayed
row projects the approval's user-addressed matter.

Approved effects go to their domain executor, through exact tool replay, or
through the live call that filed a local Desk click approval. The
[door's authority checks](ONE_DOOR.md#authority-and-receipts) apply, and
`ApprovalExecution` submits the Desk call's outcome to the shared receipt owner.
While `ApprovalExecutionOwners` holds a returned outcome in process, a
matching authorized decision can save its owed receipt without dispatching
again. A Desk click reports a receipt-save failure with the available effect
evidence. The local approval row in Inbox offers **Save receipt** while that
outcome remains in process. The Desk call executes inline, and exiting before
the receipt is saved loses the retained outcome. For exact tool replay, the
durable spend fence prevents repeating a spent effect whose outcome was lost.
The inbox checks for an existing result under its write lock before recording
interrupted or blocked replay evidence. A stale scan keeps the saved result.
[Stop](STOP.md) governs settlement after cancellation.

## Approval receipts

`MacSyncActionRouter` returns `status`, `effects` and a JSON-encoded `outcome`
when the drawn `faceAction` owner returns an outcome. Payload refusals such
as a missing operation UUID return `status`, `ok`, `code` and `message`.
The legacy approval response reports
`decisionAccepted`, `decisionStatus` and `decision` separately from the
approved action's `result_class` and `executionStatus`. Legacy responses
can include canonical approval and Inbox readbacks, with readback errors
reported separately from the committed decision.

`ContactThread` inserts healed conversation receipts before newer transcript
rows or updates the existing receipt by approval ID. Other saved rows keep
their original bytes. Receipt healing removes an interrupted final append under
the transcript lock. Malformed committed rows leave the receipt write unavailable.

`MacSyncEngine` signs the string-valued response with the pairing HMAC and
retains completed results at `responses/<msgId>.json` before `iCloudBridge`
publishes `icloud_action_response`. See the
[phone's signature and correlation checks](mobile_companion.md#remote-actions-and-snapshots).

`ApprovalInbox` owes a reporting turn to an originating approval
conversation or a retained reporting claim. Mirroring a review card creates
no reporting obligation. At 300 records it evicts the oldest eligible
terminal rows. Current-life pending approvals, approvals awaiting execution
receipts and unsettled reporting retain their places. Prior-life unexecuted
work and reporting read stopped and can become history. Admission refuses
when there is no eligible space. `ForPerson` projects the one matter into
the Inbox and other owed doors. See [Experience](EXPERIENCE.md) for how
those deliveries settle.

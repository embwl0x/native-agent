# Pair iPhone or iPad with the Mac

Set up the phone's connection, confirm the device that can decide approvals,
and remove or repair a pairing. `PairingStore` owns the phone's pairing state.
`PairedPhoneStore` owns the Mac's approval authority.

## Connect

Use the same Apple Account on both devices and a Mac build with the matching
CloudKit container. Keep NativeAgent open on the awake Mac.

1. Open **Pair with Mac** on the phone. If the pairing key has yet to appear,
   open **Control → Connectors → iPhone** on Mac and tap **Check for Mac** on
   the phone.
2. Tap **Connect**. `PairingView` rereads the Mac's published key before
   submitting the device request. If the phone remains unsigned, it shows
   the missing-key error and ends the attempt before sending a request.
3. Match both four-character code groups shown on the phone to the request
   on the Mac, then choose **Pair** on the Mac. Wait for the phone to accept
   the Mac's confirmation.

The Mac's **Pair** action promotes the pending device and records an acceptance
it owes the phone. The Mac's `iCloudBridge` sends the signed confirmation,
and `PairingStore` acknowledges that acceptance by echoing its ID. A legacy
acceptance without an ID uses an empty echo. While acknowledgement is owed,
`PairedPhoneStore` refuses an earlier echo and `MacSyncActionRouter` resends
the current acceptance. An already-confirmed phone receives success.
The Mac's device row shows **Waiting for it to confirm** until it receives
the matching acknowledgement, then shows **Can approve**. The phone's
**Connection** pairing line shows
whether it is still acknowledging, the Mac refused the acknowledgement,
or the acknowledgement could not reach it.
[Mobile transport](mobile_companion.md#transport-architecture)

If **Check for Mac** still shows the key missing, read the Mac iPhone page's
connection status and use **Check iCloud delivery** there.

For what the iPhone has already reported, read home for its last senses and
their ages. A live request requires recent verified phone contact and returns
the pairing's reason immediately when reachability is unconfirmed.

## Approval authority

`PairingSecret` publishes shared pairing material through the CloudKit
private database. `PhoneSigningIdentity` keeps a separate device-local
Ed25519 private key in Keychain using `AfterFirstUnlockThisDeviceOnly`,
with synchronization disabled. `DeviceApprovalSignature` binds the device
ID to the SHA-256 fingerprint of that public key and verifies its signature
over the action envelope. The outer HMAC covers the device signature too.

`MacSyncActionRouter` checks `PairedPhoneStore` before dispatch.
The action gate requires a valid signature and `paired` status in
`paired_phones.json` at the Mac data root. The confirmation flag settles
the handshake's owed acknowledgement. Missing storage starts empty.
Unreadable or malformed authority refuses the action. [Action wire contract](approval-schema.md)

**Remove** on the Mac withdraws that device's authority. A retained removed
entry fences delayed messages. An explicit new Connect request can seek
confirmation again. Pairing never applies a previously refused decision.

## Repair connection

On the phone, **Control → Connection → Repair connection** runs through
`MacBridgeClient`. It reconciles local pending action records, clears the
phone's local pairing material and connection delivery history, and reopens
pairing. Mac and CloudKit data survive this repair. Use the setup above to
reconnect. [Data and deletion](../PRIVACY.md#retention-and-deletion)

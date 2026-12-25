# Pair iPhone or iPad with the Mac

Connect a phone, confirm which device may answer approvals, and remove or repair a pairing.
`PairingStore` owns the phone's pairing state; `PairedPhoneStore` owns the Mac's approval authority.

## Connect

Use the same Apple Account on both devices, and keep NativeAgent open on the awake Mac. The Mac
build needs the matching CloudKit container.

No iPhone app yet: the agent's first card on the Mac has a code that opens its App Store page. No
Mac app yet: **Send the Mac app to your Mac** on the phone's first screen shares its download link.

1. Open **Pair with Mac** on the phone. If the Mac’s key hasn’t appeared, tap **Check for Mac**.
   A notice below the button explains any trouble with iCloud, the account or storage on the phone.
2. When the key arrives the phone asks to pair automatically. **Connect** asks again. The phone
   shows its own code while asking. If the Mac accepts immediately, pairing goes straight through.
3. Once the Mac’s signed reply says this request is waiting, the phone directs you to
   **Control → Connectors → iPhone** on the Mac. Choose **Pair** only if both four-character
   groups match. A card in the open Mac conversation may arrive first. You can pair there too.
   After **Not now**, the request stays in Connectors. Asking again leaves the same request there.

**Stop waiting** ends the wait on the phone. It leaves any request on the Mac in place.
Stopping, leaving the screen, a failure or a change of key clears the code and directions.
A late reply to an earlier **Connect** cannot bring them back.

If there’s no reply, keep both devices online and choose **NativeAgent → Check for updates…** on
your Mac. Silence alone says nothing about the Mac’s version. If the phone couldn’t send the
request, tap **Connect** again once the Mac app is open.

Only the user can choose **Pair** on the Mac. The card and Connectors share the same decision
through `InlineInteractionCoordinator.pairPhone`.

Before iOS asks for notifications, the microphone or the camera, the phone says in a line what it is
for (`PhoneAsk`). Notifications are asked for once the phone is paired, the other two at first use.

**How the two confirm.** **Pair** promotes the pending device and records an acceptance the Mac owes
the phone. `iCloudBridge` sends it signed, and `PairingStore` saves its fingerprint with the exact
pairing key in Keychain before acknowledging it by echoing its ID. The Mac resends the current
acceptance until that echo comes, and refuses the echo of an earlier one. A new key starts
unconfirmed. If Keychain is unreadable for a moment, the earlier confirmation keeps iCloud working
while pairing status waits, and an acceptance that could not be saved is taken at the next read.

The Mac's device row shows **Waiting for it to confirm** until the acknowledgement arrives, then
**Can approve**. The phone's **Connection** says whether it is still acknowledging, the Mac refused,
or the acknowledgement could not reach it. If **Check for Mac** still can’t find the key,
read the connection status on the Mac's iPhone page and use **Check iCloud delivery** there.
[Mobile transport](mobile_companion.md#transport-architecture)

## Move to another Mac

One Apple Account has one Mac for all its iPhones and iPads. Bringing the agent from a copy
leaves that choice alone. On the Mac you want to answer, open **Control → Connectors → iPhone**
and choose **Use my iPhone with this Mac**. Open NativeAgent on the phone. If asked, compare
the code and choose **Pair** on that Mac. The phone shows the Mac’s name during pairing and
in **Settings → Connection** once the current Mac has sent it. The code is what you match,
even when two Macs share a name.

Wait for replies you need before switching. Messages already taken belong to the Mac that
took them. [Unsent messages](mobile_companion.md#transport-architecture) stay with their pairing.
A move leaves the old Mac’s local device records in place. Once it sees the move, that Mac
shows **Not connected here** and can still remove a device. Pending requests stop offering
**Pair** there. An open card cannot pair a device or confirm a pairing on the former Mac.

## The key names the place

The pairing key names the conversation's zone (`ZoneName.zone(pairing:)`), and the request to pair,
the Mac's answer and the phone's acknowledgement are letters in it. The Mac lays the zone as soon as
it holds the pairing, before any phone has asked, and lays the conversation in it only once a phone
is there.

| When | What happens |
| --- | --- |
| First pairing | The phone reads the key and stands in its zone. It can read and write there before it is accepted, and authority to approve starts only with **Pair** on the Mac |
| A second phone or iPad | The same key and the same zone. Each device keeps its own record there, and is accepted by itself |
| Removed, then paired again | The Mac refuses what a removed device writes. A new Connect request is a new letter, answered when the user chooses **Pair** |
| A new key while the phone sleeps | The former zone is gone. The phone finds it missing, reads the key again and stands in the new zone. What waited stays, marked **Saved from an earlier pairing** |
| Another Mac takes the account | The published key changes, so the phone does the same. The first Mac stops writing when it reads the change on a pairing notification, wake, reconnection, launch or delivery check. Its zone stays in iCloud until that Mac or the user takes it out |
| The user deletes the data in iCloud settings | The Mac makes the zone again and lays everything it holds; the phone waits meanwhile and sends again what the Mac had not taken |
| iCloud is full | Nothing is lost: a message waits on the phone and says why, and the Mac names it in its connection status |
| Signed out of iCloud | Both keep what they hold and say so; reading starts again when the account returns |

## Approval authority

`PairingSecret` publishes shared pairing material through the CloudKit private database.
`PhoneSigningIdentity` keeps a separate Ed25519 private key in this device's Keychain, never synced
and readable after the first unlock. `DeviceApprovalSignature` binds the device ID to the SHA-256
fingerprint of that public key and verifies its signature over the action envelope; the outer HMAC
covers the device signature too.

`MacSyncActionRouter` checks `PairedPhoneStore` before dispatch: a valid signature, and `paired` in
`paired_phones.json` at the Mac data root. Missing storage starts empty. Unreadable or malformed
authority refuses the action. [Action wire contract](approval-schema.md)

**Remove** on the Mac withdraws that device's authority, and what it kept of the device refuses
delayed messages. A new Connect request can ask again. Pairing never applies a decision refused
before it.

## Repair connection

On the phone, **Settings → Connection → Repair connection** (`PairedMacClient`) reconciles local
pending actions, clears the phone's pairing material and connection delivery history, and reopens
pairing. What the Mac and CloudKit hold survives it. [Data and
deletion](../PRIVACY.md#retention-and-deletion)

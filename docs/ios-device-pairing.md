# Pair iPhone or iPad with the Mac

Use your phone or iPad for chat and decide which devices can answer approvals.

## Connect

Use the same Apple Account on both devices, and keep NativeAgent open on the awake Mac. For a source
build, check that both apps use the same CloudKit container.

**Chat can sync before you choose Pair.** A device using the same Apple Account and shared
key can read and send chat messages while its request is waiting. **Pair** lets that device
submit signed actions, including approval decisions. **Remove** withdraws that authority.
It leaves the shared key and existing copies in place. [How the checks work](#approval-authority)

The first card on the Mac has a code for the App Store. **Send the Mac app to your Mac**
on the phone’s first screen shares the Mac download link. **Write now** saves a draft here.
After setup, choose **Settings → Refresh connection** and press Send yourself.

1. Open **Pair with Mac** on the phone. If the Mac’s key hasn’t appeared, tap **Check for Mac**.
   A notice below the button explains any trouble with iCloud, the account or storage on the phone.
2. On Welcome or Pair with Mac, the phone asks automatically when the key arrives. **Connect** asks again. The phone
   shows its own code while asking. If the Mac accepts immediately, pairing goes straight through.
3. Once the Mac’s signed reply says this request is waiting, the phone directs you to
   **Control → Connectors → iPhone** on the Mac. Choose **Pair** only if both four-character
   groups match. A card in the open Mac conversation may arrive first. You can pair there too.
   After **Not now**, the request stays in Connectors. Asking again leaves the same request there.

**Stop waiting** ends the wait on the phone. It leaves any request on the Mac in place.
Stopping, leaving the screen, a failure or a change of key clears the pairing directions.
A late reply to an earlier **Connect** cannot bring them back.
**Settings → Connection** shows this device’s code so you can identify it on the Mac.

If there’s no reply, keep both devices online and choose **NativeAgent → Check for updates…** on
your Mac. Silence alone says nothing about the Mac’s version. If the phone couldn’t send the
request, tap **Connect** again once the Mac app is open.

Only the user can choose **Pair** on the Mac. The card and Connectors share the same decision
through `InlineInteractionCoordinator.pairPhone`.

Before iOS asks for notifications, the microphone or the camera, the phone says in a line what it is
for (`PhoneAsk`). Notifications can be requested with the key alone, the other two at first use.

**How the two confirm.** **Pair** promotes the pending device and records an acceptance the Mac owes
the phone. `iCloudBridge` sends it signed, and `PairingStore` saves its fingerprint with the exact
pairing key in Keychain before acknowledging it by echoing its ID. The Mac resends the current
acceptance until that echo comes, and refuses the echo of an earlier one. A new key starts
unconfirmed. If Keychain is unreadable for a moment, the earlier confirmation keeps iCloud working
while pairing status waits, and an acceptance that could not be saved is taken at the next read.

Ordinary launch checks this device’s signed pairing status without asking to pair. Offline,
the phone labels its last known pairing. The Mac's device row shows **Waiting for it to confirm** until the acknowledgement arrives, then
**Can approve**. The phone's **Connection** says whether it is still acknowledging, the Mac refused,
or the acknowledgement could not reach it. If **Check for Mac** still can’t find the key,
read the connection status on the Mac's iPhone page and use **Check iCloud delivery** there.
[Device sync](device-sync.md#transport-architecture)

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

The shared key identifies the private iCloud space for this connection. The Mac creates
it before a phone asks to pair. [When the Mac publishes chats](device-sync.md#transport-architecture)

| When | What happens |
| --- | --- |
| First pairing | [Chat and approval access](#connect) start at different times |
| A second phone or iPad | The devices share a key and zone. Choose **Pair** separately for each device you want to authorize |
| Removed, then paired again | The device can ask again with **Connect**. It needs a new **Pair** decision to answer approvals |
| A new key while the phone sleeps | The former zone is gone. The phone finds it missing, reads the key again and stands in the new zone. What waited stays, marked **Saved from an earlier pairing** |
| Another Mac takes the account | The published key changes, so the phone does the same. The first Mac stops writing when it reads the change on a pairing notification, wake, reconnection, launch or delivery check. Its zone stays in iCloud until that Mac or the user takes it out |
| The user deletes the data in iCloud settings | The Mac recreates the zone. Active conversations can sync again. The phone can resend messages the Mac hadn’t taken |
| iCloud is full | A message waits on the phone and says why, and the Mac names it in its connection status |
| Signed out of iCloud | Both keep what they hold and say so; reading starts again when the account returns |

## Approval authority

`PairingSecret` publishes shared pairing material through the CloudKit private database.
`PhoneSigningIdentity` keeps a separate Ed25519 private key in this device's Keychain, never synced
and readable after the first unlock. `DeviceApprovalSignature` binds the device ID to the SHA-256
fingerprint of that public key and verifies its signature over the action envelope; the outer HMAC
covers the device signature too.

For Inbox actions other than pairing, `MacSyncActionRouter` requires a valid device signature
and `paired` status from `PairedPhoneStore` in `paired_phones.json` at the Mac data root.
Missing storage starts empty. Unreadable or malformed authority refuses the action.
[Action wire contract](approval-schema.md)

The Mac can accept signed actions after **Pair**, even while it waits for the phone to confirm.
**Can approve** appears after confirmation. **Remove** marks the device removed and closes open
pairing cards for it. While removed, it can request pairing again but the Mac refuses other
Inbox actions from it. Pairing again doesn’t replay a refused decision.

Chat has a different check. The Mac verifies the shared key on incoming messages. Removing a
device doesn’t revoke that key or guarantee that the device can no longer read or send chat.
[How conversations sync](device-sync.md#transport-architecture)

## Repair connection

**Settings → Connection → Repair connection** pauses sending and sensing while the phone
renews its key. Drafts stay editable in their chats. The same pairing keeps places and sense
choices and checks outstanding messages before resuming. Only a confirmed change of Mac leaves
the old pairing. The Mac and iCloud keep their data. [Data and
deletion](../PRIVACY.md#retention-and-deletion)

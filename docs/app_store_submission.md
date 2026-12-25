# NativeAgent Mobile App Store submission

Prepare the iPhone and iPad listing, the review instructions and the signed archive.
`NativeAgentMobileApp` uses the Mac agent over the paired transport, so review needs the exact
compatible Mac build and the means to connect a provider.

## Listing

The listing's text is in `distribution/ios/metadata/en-US/`, which `script/ios_release.sh` checks.
The name is NativeAgent and the primary category Productivity. Supply in App Store Connect the
copyright line, review contact, provider access instructions and the exact Mac download URL; the
build supplies the support and privacy URLs. Call the Desk page **Table**, as the phone does, in the
listing and in screenshots, and use sample content in both.
[Support](https://nativeagent.app/support) · [Privacy](https://nativeagent.app/privacy)

## Permissions and capabilities

`project.yml` and the target entitlements declare these. Reconcile them with the exact signed
archive.

| Declaration | Source owner and purpose |
| --- | --- |
| Microphone and Speech | `VoiceLine` listens while the voice key is held or the line is open, and turns speech into words on the device. |
| Camera and location when in use | The composer's attach menu takes a photo, and `PhoneRequests` handles the photo and location the agent asks for, on the user's yes. `PhonePlaces` saves locations. |
| Always location, Motion, Focus, Photos, and Media & Apple Music | `PhonePlaces` and `PhoneSenses` supply opted-in readings. Chat can attach chosen photos. [What the readings share](mobile_companion.md#where-the-user-is) |
| CloudKit in the Share extension | `ShareSending` sends what the user shares without opening the app. The Share App ID needs the iCloud capability with the app's container. |
| Production CloudKit and remote notifications | `CloudKitDeviceTransport` and `NativeAgentMobilePushDelegate` support paired messages and wakes. |
| Audio in the background and Live Activities | A voice line can continue in the background. Starting outside the app requires a Live Activity through recording. The activity stays for the spoken reply. |
| Communication and time-sensitive notifications | Check `com.apple.developer.usernotifications.communication` and `com.apple.developer.usernotifications.time-sensitive` in the signed app. `NotificationService` prepares what an alert shows. |
| Shared App Group | `SharedChatInbox` keeps what the user shares until it has gone, `SharedPairingKey` keeps the pairing key where the Share extension can sign with it, and `PhoneGlance` leaves the widget its one thing. |

The mobile target also declares CloudDocuments and an iCloud container for it, which no code uses;
`script/ios_release.sh` checks both.

The privacy manifest declares no tracking and gives required reasons for file timestamps and
UserDefaults. The project declares `ITSAppUsesNonExemptEncryption` as false. Complete the privacy,
age-rating and export answers for the archive and its distribution. [Privacy policy](../PRIVACY.md)

## Review notes draft

> This companion uses the agent running in NativeAgent on Mac. Keep that Mac awake with NativeAgent open for
> live replies and actions.
>
> - Mac download: [PUBLIC_MAC_DOWNLOAD_URL]
> - Builds: [IOS_VERSION_AND_BUILD], [MAC_VERSION_AND_BUILD]
> - Provider setup: [REVIEW_PROVIDER_SETUP]
>
> Complete Mac setup and use the same Apple Account on both devices. Open **Pair with Mac** on the phone.
> The phone shows its code while asking to pair. If the phone says the request is waiting, open
> **Control → Connectors → iPhone** on the Mac. Choose **Pair** only if both codes match.
> Once paired, send one message from the phone and read the reply in that conversation.

`PairingView` also has **Skip**, which opens the app without pairing. Live requests still need the
paired Mac. [Pairing and confirmation](ios-device-pairing.md)

The Mac dependency raises a minimum-functionality question under Apple's standalone-app guidance.
Settle one path before submission: an App Review position that supports the paired design, or an
unpaired iOS experience that is useful by itself while the agent stays on the Mac. [App Review
Guideline 4.2.3(i)](https://developer.apple.com/app-store/review/guidelines/#minimum-functionality)

## Archive and submission

From clean source, set `NATIVEAGENT_PRODUCTION_CLOUDKIT_SCHEMA` to the production schema export.
`./script/ios_release.sh --preflight` checks local readiness and Apple account inputs, and
`./script/ios_release.sh --archive --export` makes a signed archive and a local export. Exit 2 is a
local or source blocker, exit 3 missing account material. The script never uploads: submission is a
separate App Store Connect action.

`iOS/NativeAgentMobile/Config/CanonicalIdentifiers.xcconfig` owns the IDs. Inspect the exact app and
extension entitlements, the archive's version and build, and the embedded privacy manifest. The Mac
and phone must resolve the same production CloudKit container: install both builds and verify
pairing and a chat round trip before claiming they are compatible. [Mac release
setup](release_setup.md#device-sync) · [Share extension](ios-sharing.md)
